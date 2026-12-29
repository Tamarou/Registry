#!/usr/bin/env perl
# ABOUTME: Unit tests for OAuthClient: dynamic registration, redirect URI trust, name limits and pruning.
# ABOUTME: Loopback redirects are accepted in every mode and matched exactly, as strings.
use 5.42.0;
use warnings;
use utf8;

use Test::More;
use Test::Mojo;
use Test::Exception;

use lib qw(lib t/lib);
use Test::Registry::DB;
use Registry::DAO::OAuthClient;
use Registry::DAO::User;

my $t  = Test::Registry::DB->new;
my $db = $t->db;

my $ok = 'https://claude.ai/api/mcp/auth_callback';

sub refused_with ( $error, %meta ) {
    my %full = ( client_name => 'Claude', redirect_uris => [$ok], %meta );
    my $e = do { local $@; eval { Registry::DAO::OAuthClient->register( $db, \%full ); 1 } ? undef : $@ };
    my $what = join ',', map { "$_=" . ( ref $meta{$_} ? join( '|', $meta{$_}->@* ) : $meta{$_} ) } sort keys %meta;
    $what =~ s/([^\x20-\x7e])/sprintf '\\x{%X}', ord $1/ge;    # keep TAP output plain ASCII
    isa_ok $e, 'Registry::DAO::OAuthClient::Refused', "refused: $what" or return;
    is $e->error, $error, "  with $error";
    ok length $e->description, '  and a sentence';
}

subtest 'registers a client with https and loopback redirect uris' => sub {
    my $c = Registry::DAO::OAuthClient->register( $db, {
        client_name   => 'Claude',
        redirect_uris => [ $ok, 'http://localhost:33418/callback' ],
        scope         => 'ignored',
    } );
    my $reg = $c->as_registration;
    is $reg->{token_endpoint_auth_method}, 'none';
    is $reg->{client_id}, $c->id;
    like $reg->{client_id_issued_at}, qr/^\d+$/, 'issued_at is epoch seconds';
    is_deeply $reg->{grant_types}, [qw( authorization_code refresh_token )];
    is_deeply $reg->{response_types}, ['code'];
    ok $c->allows_redirect($ok);
    ok !$c->allows_redirect("$ok/"), 'exact match only';
    ok !$c->allows_redirect('http://localhost:1/callback'), 'a loopback port is not a wildcard';
    is( Registry::DAO::OAuthClient->find_client( $db, $c->id )->client_name, 'Claude' );
    is( Registry::DAO::OAuthClient->find_client( $db, 'not-a-uuid' ), undef );
};

subtest 'loopback redirect uris are accepted in production mode too' => sub {
    local $ENV{DB_URL} = $t->uri;
    my $app = Test::Mojo->new('Registry')->app;
    $app->mode('production');
    is $app->mode, 'production';
    my $c = Registry::DAO::OAuthClient->register( $app->dao, {
        client_name => 'Claude Code', redirect_uris => [ 'http://localhost:33418/callback', 'http://127.0.0.1:8080/cb' ] } );
    ok $c->allows_redirect('http://127.0.0.1:8080/cb');
};

subtest 'refuses redirect uris it cannot trust' => sub {
    refused_with( 'invalid_redirect_uri', redirect_uris => [$_] ) for
        'http://claude.ai/cb', 'https://claude.ai/cb#x', 'https://u:p@claude.ai/cb',
        'javascript:alert(1)', 'http://localhost.evil.com/cb', '', 'https:///cb',
        'http://127.0.0.1@evil.com/', 'http://[::1]:8080/', "https://claude.ai/c\nb", "https://claude.ai/c\x00b",
        'http://localhost:0/cb', 'http://localhost:65536/cb', 'https://claude.ai/' . ( 'a' x 2000 ), {};
    refused_with( 'invalid_redirect_uri', redirect_uris => 'https://x' );
    refused_with( 'invalid_redirect_uri', redirect_uris => [] );
    refused_with( 'invalid_redirect_uri', redirect_uris => [ ($ok) x 11 ] );
};

# Where a browser goes is not always what Perl reads as the host, and a person decides by it.
subtest 'refuses an address of which it cannot say where a browser goes' => sub {
    refused_with( 'invalid_redirect_uri', redirect_uris => [$_] ) for
        'https://evil.example\\.claude.ai/cb', 'https://evil.example%2F.claude.ai/cb', 'https://evil.example%23.claude.ai/cb',
        'https://claude.ai%20.evil.example/cb', 'https://@evil.example/cb', 'https://claude.ai:/cb', 'https://claude.ai:443x/cb',
        'https://claude..ai/cb', 'https://.claude.ai/cb', 'https://2130706433/cb', 'https://0x7f.1/cb', 'https://127.1/cb',
        'https://0177.0.0.1/cb', 'https://127.0.0.1./cb', 'https://256.1.1.1/cb', 'https://[::1/cb', 'https://[claude.ai]/cb', 'https://[1::2::3]/cb';
};

subtest 'says where an answer is sent' => sub {
    my $here = 'an app on this computer';
    for my $of (
        [ 'https://claude.ai/api/mcp/auth_callback' => 'claude.ai' ],
        [ 'https://CLAUDE.ai:443/cb'                => 'claude.ai' ],
        [ 'https://claude.ai:8443/cb'               => 'claude.ai:8443' ],
        [ 'https://claude.ai.evil.example/cb'       => 'claude.ai.evil.example' ],
        [ 'https://evil.example/claude.ai?claude.ai' => 'evil.example' ],
        [ 'https://%65vil.example/cb'               => 'evil.example' ],
        [ "https://cl\x{430}ude.ai/cb"              => 'xn--clude-5ve.ai' ],
        [ 'https://xn--clude-5ve.ai/cb'             => 'xn--clude-5ve.ai' ],
        [ 'https://192.0.2.7/cb'                    => '192.0.2.7' ],
        [ 'https://[2001:DB8:0:0:0:0:0:1]:444/cb'   => '[2001:db8::1]:444' ],
        [ 'https://' . ( 'a' x 60 . '.' ) x 20 . 'example/cb' => ( 'a' x 60 . '.' ) x 20 . 'example' ],
        ( map { [ $_ => $here ] } 'http://localhost:33418/cb', 'http://127.0.0.1:8080/cb', 'https://LOCALHOST/cb', 'https://localhost./cb',
            'https://claude.ai.localhost/cb', 'https://127.9.9.9/cb', 'https://[::1]:9/cb', 'https://[0:0:0:0:0:0:0:1]/cb' ),
    ) {
        my ( $uri, $place ) = @$of;
        my $c = Registry::DAO::OAuthClient->register( $db, { client_name => 'Claude', redirect_uris => [$uri] } );
        ( my $what = substr $uri, 0, 60 ) =~ s/([^\x20-\x7e])/sprintf '\\x{%X}', ord $1/ge;
        ok $c->allows_redirect($uri), $what;
        is $c->answers_go_to($uri), $place, '  goes to ' . substr $place, 0, 60;
    }
};

subtest 'an address that was registered before it was refused is not allowed' => sub {
    my $uri = 'https://evil.example\\.claude.ai/cb';
    my $c   = Registry::DAO::OAuthClient->create( $db->db, { client_name => 'Claude', redirect_uris => [ $uri, $ok ] } );
    ok !$c->allows_redirect($uri), 'the bad one';
    ok $c->allows_redirect($ok),   'the good one is';
};

subtest 'a port in other digits is refused without a warning' => sub {
    my @warned;
    local $SIG{__WARN__} = sub { push @warned, @_ };
    refused_with( 'invalid_redirect_uri', redirect_uris => ["https://claude.ai:\x{0664}\x{0664}\x{0664}/cb"] );
    is_deeply \@warned, [], 'and nothing is warned of';
};

subtest 'refuses names that look blank or hide something' => sub {
    refused_with( 'invalid_client_metadata', client_name => $_ ) for
        "\x{3164}", "\x{2800}", "\x{FFA0}", "\x{115F}\x{1160}", "\x{1D159}", "\x{34F}", "\x{FE0F}", "\x{E0100}", "\x{A0}\x{3000}", "\x{301}",
        "\x{200B}", "\x{2028}", "Claude\x{3164}", "Cl\x{2800}aude", "Claude\x{2029}by Registry";
    is Registry::DAO::OAuthClient->register( $db, { client_name => $_, redirect_uris => [$ok] } )->client_name, $_, 'others are taken'
        for 'Claude Code (2)', "\x{30AF}\x{30ED}\x{30FC}\x{30C9}", "Jose\x{301}", "\x{0639}\x{0631}";
};

subtest 'refuses names it cannot show' => sub {
    refused_with( 'invalid_client_metadata', client_name => '' );
    refused_with( 'invalid_client_metadata', client_name => "Claude\nAllow all" );
    refused_with( 'invalid_client_metadata', client_name => "Claude \x{202E}evil" );
    refused_with( 'invalid_client_metadata', client_name => '   ' );
    refused_with( 'invalid_client_metadata', client_name => 'x' x 201 );
    refused_with( 'invalid_client_metadata', grant_types => ['implicit'] );
    refused_with( 'invalid_client_metadata', response_types => ['token'] );
};

subtest 'stores a name holding markup as text' => sub {
    is Registry::DAO::OAuthClient->register( $db, { client_name => '<script>x</script>', redirect_uris => [$ok] } )->client_name,
        '<script>x</script>';
};

subtest 'prunes unused clients older than a day, keeps used ones' => sub {
    my $user = Registry::DAO::User->create( $db, { username => 'oauth_prune', email => 'prune@example.com', name => 'P' } );
    my $mk   = sub { Registry::DAO::OAuthClient->register( $db, { client_name => $_[0], redirect_uris => [$ok] } )->id };
    my ( $stale, $used_code, $used_token, $fresh ) = map { $mk->($_) } qw( stale code token fresh );
    $db->db->query( q{
        INSERT INTO oauth_authorization_codes (code_hash, client_id, user_id, tenant_id, redirect_uri, code_challenge, scopes, resource, expires_at)
        VALUES ('c1', ?, ?, gen_random_uuid(), 'r', 'x', '{registry:read}', 'r', now())
    }, $used_code, $user->id );
    $db->db->query( q{
        INSERT INTO oauth_tokens (token_hash, kind, grant_id, client_id, user_id, tenant_id, scopes, resource, expires_at)
        VALUES ('t1', 'access', gen_random_uuid(), ?, ?, gen_random_uuid(), '{registry:read}', 'r', now())
    }, $used_token, $user->id );
    $db->db->query( q{UPDATE oauth_clients SET created_at = now() - interval '25 hours' WHERE id IN (?, ?, ?)},
        $stale, $used_code, $used_token );
    $mk->('trigger');
    my %left = map { $_->[0] => 1 } $db->db->query('SELECT id FROM oauth_clients')->arrays->each;
    ok !$left{$stale}, 'the unused old client is gone';
    ok $left{$_}, 'kept: ' . $_ for $used_code, $used_token, $fresh;
};

done_testing;
