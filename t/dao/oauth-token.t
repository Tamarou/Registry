#!/usr/bin/env perl
# ABOUTME: Unit tests for OAuthToken: tenant-bound authentication, refresh rotation with its 30 second grace, and revocation.
# ABOUTME: The grace is pinned at 29 and 30 seconds by ageing rotated_at inside one transaction, never by sleeping.
use 5.42.0;
use warnings;
use utf8;

use Test::More;
use Digest::SHA qw( sha256_hex );

use lib qw(lib t/lib);
use Test::Registry::DB;
use Test::Registry::Connector qw( rotated_seconds_ago );
use Test::Registry::Fork qw( forget_inherited_handles reap );
use POSIX ();
use Registry::DAO::OAuthClient;
use Registry::DAO::OAuthToken;
use Registry::DAO;
use Registry::DAO::OAuthAuthorizationCode;
use MIME::Base64 qw( encode_base64url );
use Digest::SHA qw( sha256 );
use Registry::DAO::User;

my $t  = Test::Registry::DB->new;
my $db = $t->db;

use constant Token => 'Registry::DAO::OAuthToken';

my $admin  = Registry::DAO::User->create( $db, { username => 'oauth_tok_admin', email => 'tok@example.com', name => 'T', password => 'pw' } );
my $friend = Registry::DAO::User->create( $db, { username => 'oauth_tok_friend', email => 'friend@example.com', name => 'F', password => 'pw' } );
my $ok     = 'https://claude.ai/api/mcp/auth_callback';
my $client = Registry::DAO::OAuthClient->register( $db, { client_name => 'Claude', redirect_uris => [$ok] } );
my $other  = Registry::DAO::OAuthClient->register( $db, { client_name => 'Other', redirect_uris => [$ok] } );
my ( $tenant_id, $other_tenant_id ) = map { $db->db->query('SELECT gen_random_uuid()')->array->[0] } 1 .. 2;

sub new_pair ( $user = $admin, $c = $client ) {
    my $grant = $db->db->query('SELECT gen_random_uuid()')->array->[0];
    return Token->issue_pair( $db, {
        grant_id => $grant, client_id => $c->id, user_id => $user->id, tenant_id => $tenant_id,
        scopes => ['registry:read'], resource => 'https://example.com/mcp',
    } );
}
my %who = ( client_id => $client->id, tenant_id => $tenant_id );

sub refused ( $code, $label ) {
    my $e = do { local $@; eval { $code->(); 1 } ? undef : $@ };
    isa_ok $e, 'Registry::DAO::OAuthClient::Refused', $label or return;
    is $e->error, 'invalid_grant', '  with invalid_grant';
}

subtest 'an access token authenticates in its tenant only' => sub {
    my $pair = new_pair();
    is $pair->{token_type}, 'Bearer';
    is $pair->{expires_in}, 3600;
    is $pair->{scope}, 'registry:read';
    like $pair->{access_token},  qr/\Aroa_[A-Za-z0-9_-]{43}\z/;
    like $pair->{refresh_token}, qr/\Aror_[A-Za-z0-9_-]{43}\z/;
    my $tok = Token->authenticate( $db, $pair->{access_token}, $tenant_id );
    ok $tok, 'authenticates';
    is $tok->user_id, $admin->id;
    is $tok->tenant_id, $tenant_id;
    ok $tok->last_used_at, 'and marks last use';
    ok !Token->authenticate( $db, $pair->{access_token}, $other_tenant_id );
    ok !Token->authenticate( $db, $pair->{refresh_token}, $tenant_id ), 'a refresh token is not an access token';
    ok !Token->authenticate( $db, 'roa_unknown', $tenant_id );
    ok !Token->authenticate( $db, $pair->{access_token}, 'not-a-uuid' );
};

subtest 'an expired or revoked access token does not authenticate' => sub {
    my $pair = new_pair();
    Token->find( $db, { token_hash => sha256_hex( $pair->{access_token} ) } )
        ->update( $db, { expires_at => \q{now() - interval '1 second'} } );
    ok !Token->authenticate( $db, $pair->{access_token}, $tenant_id ), 'expired';
    my $p2 = new_pair();
    ok Token->authenticate( $db, $p2->{access_token}, $tenant_id );
    Token->find( $db, { token_hash => sha256_hex( $p2->{access_token} ) } )->update( $db, { revoked_at => \'now()' } );
    ok !Token->authenticate( $db, $p2->{access_token}, $tenant_id ), 'revoked';
};

subtest 'rotation issues a new pair and retires the old' => sub {
    my $pair = new_pair();
    my $new  = Token->rotate( $db, $pair->{refresh_token}, \%who );
    isnt $new->{refresh_token}, $pair->{refresh_token};
    is $new->{expires_in}, 3600;
    ok !Token->authenticate( $db, $pair->{access_token}, $tenant_id );
    ok  Token->authenticate( $db, $new->{access_token}, $tenant_id );
};

subtest 'a rotated refresh token presented again within 30 seconds returns a new pair and retires the pair it first bought' => sub {
    my $pair  = new_pair();
    my $old   = $pair->{refresh_token};
    my $first = Token->rotate( $db, $old, \%who );
    my $tx    = $db->begin;    # one transaction, so both statements read the same now()
    rotated_seconds_ago( $db, $old, 29 );
    my $again = Token->rotate( $db, $old, \%who );    # 29 s after the exchange: inside the grace
    $tx->commit;
    ok !Token->authenticate( $db, $first->{access_token}, $tenant_id ), 'the first pair is retired';
    ok  Token->authenticate( $db, $again->{access_token}, $tenant_id ), 'the new pair is live';
    refused( sub { Token->rotate( $db, $first->{refresh_token}, \%who ) }, 'the retired refresh token' );
    ok  Token->authenticate( $db, $again->{access_token}, $tenant_id ), 'refusing it kept the grant';
};

subtest 'the grace never leaves two live pairs from one old token' => sub {
    my $pair = new_pair();
    my $old  = $pair->{refresh_token};
    Token->rotate( $db, $old, \%who );
    my @pairs = map { Token->rotate( $db, $old, \%who ) } 1 .. 3;
    my @live  = grep { Token->authenticate( $db, $_->{access_token}, $tenant_id ) } @pairs;
    is scalar @live, 1, 'one live pair';
    is $live[0]{access_token}, $pairs[-1]{access_token}, 'the last';
    my $grants = Token->grants_for_user( $db, $admin->id );
    is scalar( grep { $_->{grant_id} eq Token->find( $db, { token_hash => sha256_hex( $pairs[-1]{refresh_token} ) } )->grant_id } @$grants ),
        1, 'grants_for_user lists the grant once';
};

subtest 'within the grace, an old token whose successor was already exchanged is a reuse' => sub {
    my $pair = new_pair();
    my $old  = $pair->{refresh_token};
    my $one  = Token->rotate( $db, $old, \%who );
    my $two  = Token->rotate( $db, $one->{refresh_token}, \%who );
    refused( sub { Token->rotate( $db, $old, \%who ) }, 'the old token' );
    ok !Token->authenticate( $db, $two->{access_token}, $tenant_id ), 'the grant is revoked';
    refused( sub { Token->rotate( $db, $two->{refresh_token}, \%who ) }, 'its newest refresh token' );
};

subtest 'reusing a rotated refresh token revokes the whole grant' => sub {
    my $pair   = new_pair();
    my $old    = $pair->{refresh_token};
    my $newest = Token->rotate( $db, $old, \%who );
    my $grant  = Token->find( $db, { token_hash => sha256_hex($old) } )->grant_id;
    my $tx     = $db->begin;    # same now() for the ageing and the reuse
    rotated_seconds_ago( $db, $old, 30 );
    refused( sub { Token->rotate( $db, $old, \%who ) }, 'at exactly 30 seconds' );
    $tx->commit;    # the revocation is kept
    ok !Token->authenticate( $db, $newest->{access_token}, $tenant_id );
    refused( sub { Token->rotate( $db, $newest->{refresh_token}, \%who ) }, 'the newest refresh token' );
    is scalar( grep { $_->{grant_id} eq $grant } Token->grants_for_user( $db, $admin->id )->@* ), 0, 'no longer listed';
};

subtest 'another client cannot rotate or revoke the token' => sub {
    my $pair = new_pair();
    refused( sub { Token->rotate( $db, $pair->{refresh_token}, { %who, client_id => $other->id } ) }, 'another client' );
    refused( sub { Token->rotate( $db, $pair->{refresh_token}, { %who, tenant_id => $other_tenant_id } ) }, 'another tenant' );
    ok !Token->revoke_presented( $db, $pair->{refresh_token}, $other->id ), 'revoke answers false';
    ok  Token->authenticate( $db, $pair->{access_token}, $tenant_id ), 'nothing changed';
    ok !Token->revoke_presented( $db, 'ror_unknown', $client->id ), 'unknown token';
    ok  Token->revoke_presented( $db, $pair->{access_token}, $client->id ), 'its own client may';
    ok !Token->authenticate( $db, $pair->{access_token}, $tenant_id ), 'revoked';
    refused( sub { Token->rotate( $db, $pair->{refresh_token}, \%who ) }, 'its refresh token, revoked with it' );
};

subtest q{revoking a person's grant leaves other people's grants} => sub {
    my $mine   = new_pair($admin);
    my $theirs = new_pair($friend);
    my $grant  = Token->find( $db, { token_hash => sha256_hex( $mine->{access_token} ) } )->grant_id;
    my $listed = Token->grants_for_user( $db, $admin->id );
    ok( ( grep { $_->{grant_id} eq $grant && $_->{client_name} eq 'Claude' } @$listed ), 'listed with the client name' );
    is Token->revoke_grant( $db, $grant, $friend->id ), 0, 'not theirs to revoke';
    ok Token->authenticate( $db, $mine->{access_token}, $tenant_id );
    ok Token->revoke_grant( $db, $grant, $admin->id ) > 0;
    ok !Token->authenticate( $db, $mine->{access_token}, $tenant_id );
    ok  Token->authenticate( $db, $theirs->{access_token}, $tenant_id ), 'the other person is untouched';
    ok !( grep { $_->{grant_id} eq $grant } Token->grants_for_user( $db, $admin->id )->@* ), 'no longer listed';
    is scalar Token->grants_for_user( $db, $friend->id )->@*, 1;
};

subtest 'an access token passed to rotate is refused' => sub {
    my $pair = new_pair();
    refused( sub { Token->rotate( $db, $pair->{access_token}, \%who ) }, 'an access token' );
    ok Token->authenticate( $db, $pair->{access_token}, $tenant_id ), 'nothing changed';
};

subtest 'an expired refresh token is refused and nothing changes' => sub {
    my $pair = new_pair();
    my $row  = Token->find( $db, { token_hash => sha256_hex( $pair->{refresh_token} ) } );
    $row->update( $db, { expires_at => \q{now() - interval '1 second'} } );
    refused( sub { Token->rotate( $db, $pair->{refresh_token}, \%who ) }, 'an expired refresh token' );
    ok Token->authenticate( $db, $pair->{access_token}, $tenant_id ), 'the access token is untouched';
    my $after = Token->find( $db, { id => $row->id } );
    ok !$after->rotated_at && !$after->revoked_at, 'and so is the refresh token';
};

subtest 'a rotated token presented by another client inside the grace is refused and the grant is kept' => sub {
    my $pair = new_pair();
    my $new  = Token->rotate( $db, $pair->{refresh_token}, \%who );
    refused( sub { Token->rotate( $db, $pair->{refresh_token}, { %who, client_id => $other->id } ) }, 'another client' );
    ok Token->authenticate( $db, $new->{access_token}, $tenant_id ), 'the grant is kept';
    ok Token->rotate( $db, $new->{refresh_token}, \%who ), 'and still rotates';
};

subtest 'a rotated token presented after a reuse revoked the grant is refused' => sub {
    my $pair = new_pair();
    my $one  = Token->rotate( $db, $pair->{refresh_token}, \%who );
    Token->rotate( $db, $one->{refresh_token}, \%who );
    refused( sub { Token->rotate( $db, $pair->{refresh_token}, \%who ) }, 'the reuse' );
    refused( sub { Token->rotate( $db, $pair->{refresh_token}, \%who ) }, 'the old token again, grant already revoked' );
    my $live = $db->db->query( q{SELECT count(*) FROM oauth_tokens WHERE grant_id = ? AND revoked_at IS NULL},
        Token->find( $db, { token_hash => sha256_hex( $pair->{refresh_token} ) } )->grant_id )->array->[0];
    is $live, 0, 'nothing of the grant is live';
};

subtest 'a retry of the old token cannot slip in while its successor is being exchanged' => sub {
    my $pair  = new_pair();
    my $first = Token->rotate( $db, $pair->{refresh_token}, \%who );    # R0 -> A1/R1
    my $grant = Token->find( $db, { token_hash => sha256_hex( $pair->{refresh_token} ) } )->grant_id;

    # A second backend exchanges R1 and holds its transaction open until the retry of R0 is waiting.
    pipe( my $from_child, my $child_out ) or die "pipe: $!";
    my $pid = fork // die "fork: $!";
    if ( !$pid ) {
        forget_inherited_handles();
        close $from_child;
        my $other_dao = Registry::DAO->new( url => $t->uri );
        my $tx        = $other_dao->begin;
        my $second    = Token->rotate( $other_dao, $first->{refresh_token}, \%who );
        syswrite $child_out, "locked $second->{access_token}\n";
        for ( 1 .. 200 ) {    # up to 10s for the retry to queue behind us
            last if $other_dao->db->query( q{SELECT 1 FROM pg_stat_activity
                WHERE wait_event_type = 'Lock' AND pid <> pg_backend_pid()} )->rows;
            select undef, undef, undef, 0.05;
        }
        $tx->commit;
        POSIX::_exit(0);
    }
    close $child_out;
    my ($a2) = ( scalar <$from_child> // '' ) =~ /\Alocked (\S+)\n\z/;
    ok $a2, 'a second backend is mid-exchange of the new refresh token';

    refused( sub { Token->rotate( $db, $pair->{refresh_token}, \%who ) }, 'the retry, now that its successor was exchanged' );
    reap($pid);
    ok !Token->authenticate( $db, $a2, $tenant_id ), 'the exchanged pair is revoked with the grant';
    is $db->db->query( q{SELECT count(*) FROM oauth_tokens WHERE grant_id = ? AND revoked_at IS NULL}, $grant )->array->[0],
        0, 'no pair is live';
};

# One backend exchanges R1 and holds its transaction open until $revoke, run here, is queued behind it.
sub live_after_racing ( $pair, $revoke ) {
    my $first = Token->rotate( $db, $pair->{refresh_token}, \%who );
    my $grant = Token->find( $db, { token_hash => sha256_hex( $pair->{refresh_token} ) } )->grant_id;
    pipe( my $from_child, my $child_out ) or die "pipe: $!";
    my $pid = fork // die "fork: $!";
    if ( !$pid ) {
        forget_inherited_handles();
        close $from_child;
        my $other_dao = Registry::DAO->new( url => $t->uri );
        my $tx        = $other_dao->begin;
        Token->rotate( $other_dao, $first->{refresh_token}, \%who );
        syswrite $child_out, "locked\n";
        for ( 1 .. 200 ) {
            last if $other_dao->db->query( q{SELECT 1 FROM pg_stat_activity
                WHERE wait_event_type = 'Lock' AND pid <> pg_backend_pid()} )->rows;
            select undef, undef, undef, 0.05;
        }
        $tx->commit;
        POSIX::_exit(0);
    }
    close $child_out;
    is scalar <$from_child>, "locked\n", 'a second backend is mid-rotation';
    $revoke->( $grant, $first );
    reap($pid);
    return $db->db->query( q{SELECT count(*) FROM oauth_tokens WHERE grant_id = ? AND revoked_at IS NULL}, $grant )->array->[0];
}

subtest 'a revoke queued behind a rotation leaves nothing of the grant live' => sub {
    is live_after_racing( new_pair(), sub ( $grant, $first ) { Token->revoke_grant( $db, $grant, $admin->id ) } ),
        0, 'revoke_grant';
    is live_after_racing( new_pair(), sub ( $grant, $first ) { Token->revoke_presented( $db, $first->{refresh_token}, $client->id ) } ),
        0, 'revoke_presented';

    my $verifier = 'v' x 43;
    my %bind = ( client_id => $client->id, user_id => $admin->id, tenant_id => $tenant_id, redirect_uri => $ok,
        scopes => ['registry:read'], resource => 'https://example.com/mcp' );
    my %match = ( client_id => $client->id, redirect_uri => $ok, tenant_id => $tenant_id, code_verifier => $verifier );
    my $code = Registry::DAO::OAuthAuthorizationCode->issue( $db, { %bind, code_challenge => encode_base64url( sha256($verifier) ) } );
    my $tx   = $db->begin;
    my $r    = Registry::DAO::OAuthAuthorizationCode->redeem( $db, $code, \%match );
    my $pair = Token->issue_pair( $db, { %bind, %$r } );
    $tx->commit;
    is live_after_racing( $pair, sub ( $grant, $first ) {
            my $tx = $db->begin;
            eval { Registry::DAO::OAuthAuthorizationCode->redeem( $db, $code, \%match ) };
            $tx->commit;
        } ), 0, 'a replayed code';
};

subtest 'a rotation after a revoke is refused' => sub {
    my $pair = new_pair();
    my $grant = Token->find( $db, { token_hash => sha256_hex( $pair->{refresh_token} ) } )->grant_id;
    Token->revoke_grant( $db, $grant, $admin->id );
    refused( sub { Token->rotate( $db, $pair->{refresh_token}, \%who ) }, 'a revoked grant' );
    my $first = new_pair();
    my $new   = Token->rotate( $db, $first->{refresh_token}, \%who );
    Token->revoke_presented( $db, $new->{access_token}, $client->id );
    refused( sub { Token->rotate( $db, $first->{refresh_token}, \%who ) }, 'a grant revoked after a rotation' );
};

subtest 'only hashes are stored' => sub {
    my $pair = new_pair();
    my $g    = Token->find( $db, { token_hash => sha256_hex( $pair->{access_token} ) } )->grant_id;
    my @rows = Token->find( $db, { grant_id => $g } );
    is scalar @rows, 2;
    for my $row (@rows) {
        my $stored = join ' ', map { ref $_ ? @$_ : $_ // '' } map { $row->$_ } qw( id token_hash grant_id kind resource );
        unlike $stored, qr/\Q$pair->{access_token}\E|\Q$pair->{refresh_token}\E/;
    }
    is $rows[0]->token_hash =~ /\A[0-9a-f]{64}\z/ ? 1 : 0, 1, 'a sha256 hex digest';
};

done_testing;
