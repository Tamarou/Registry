#!/usr/bin/env perl
# ABOUTME: Tests POST /oauth/token: PKCE code exchange, refresh rotation with its 30 second grace, and reuse detection.
# ABOUTME: Driven through the real route; the concurrency test forks two clients and holds the grant's lock between them.
use 5.42.0;
use warnings;
use experimental 'defer';
use lib qw(lib t/lib);
use Test::More;
use Test::Mojo;
use POSIX ();
use Mojo::JSON qw( decode_json );
use Mojo::Util ();
use Test::Registry::Helpers ();
use Digest::SHA qw( sha256_hex );
use Test::Registry::DB;
use Test::Registry::Mojo;
use Test::Registry::Fork qw( forget_inherited_handles reap );
use Test::Registry::Connector qw( connector_tenant connected_client authorize_code rotated_seconds_ago mcp );
use Registry::MCP;
use Registry::DAO::OAuthToken;

local $ENV{REGISTRY_BASE_DOMAINS}        = 'localhost';
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;
my $p = connector_tenant( $dao, 'sacp' );
connector_tenant( $dao, 'othertenant' );
my $db  = $dao->connect_schema('sacp')->db;
my $tid = $p->{tenant}->id;
my $h   = { Host => 'sacp.localhost' };

my $anon  = Test::Mojo->new('Registry');
my $admin = Test::Registry::Mojo->new('Registry');
my $v     = 'v' x 43;

sub connect_one { connected_client( Test::Registry::Mojo->new('Registry'), 'sacp.localhost', $p->{admin} ) }
sub token ( $form, $headers = $h ) { $anon->post_ok( '/oauth/token' => $headers => form => $form ) }
sub refresh ( $c, $rt = $c->{refresh_token} ) { token( { grant_type => 'refresh_token', refresh_token => $rt, client_id => $c->{client_id} } ) }
sub works ($access) { Registry::DAO::OAuthToken->authenticate( $db, $access, $tid) ? 1 : 0 }
sub grant_of ($plain) { $db->query( 'SELECT grant_id FROM oauth_tokens WHERE token_hash = ?', sha256_hex($plain) )->array->[0] }
sub live_in ( $grant, $where = 'true' ) {
    $db->query( "SELECT count(*) FROM oauth_tokens WHERE grant_id = ? AND revoked_at IS NULL AND $where", $grant )->array->[0];
}
sub fresh_code ( $c, $verifier = $v ) { authorize_code( $admin, 'sacp.localhost', $c->{client_id}, $c->{redirect_uri}, $verifier ) }
sub exchange ( $c, $code, %over ) {
    token( { grant_type => 'authorization_code', code => $code, redirect_uri => $c->{redirect_uri},
             client_id => $c->{client_id}, code_verifier => $v, %over } );
}
sub no_store ($t) { $t->header_is( 'Cache-Control' => 'no-store' )->header_is( Pragma => 'no-cache' ) }

# $admin is signed in once; later authorize posts reuse its session.
my $first = connect_one();
Test::Registry::Helpers::authenticate_as( $admin, $p->{admin} );

subtest 'a code and its verifier buy a token pair' => sub {
    my $code = fresh_code($first);
    exchange( $first, $code )
      ->status_is(200)->json_like( '/access_token' => qr/^roa_/ )->json_like( '/refresh_token' => qr/^ror_/ )
      ->json_is( '/token_type' => 'Bearer' )->json_is( '/expires_in' => 3600 )->json_is( '/scope' => 'registry:read' )
      ->header_is( 'Cache-Control' => 'no-store' )->header_is( Pragma => 'no-cache' );
    ok works( $anon->tx->res->json('/access_token') ), 'the access token authenticates';
};

subtest 'the wrong verifier is invalid_grant' => sub {
    my $c = connect_one();
    exchange( $c, fresh_code($c), code_verifier => 'w' x 43 )->status_is(400)->json_is( '/error' => 'invalid_grant' )
      ->json_has('/error_description')->tap( \&no_store );
};

subtest 'a redirect_uri that differs by a character is invalid_grant' => sub {
    my $c = connect_one();
    exchange( $c, fresh_code($c), redirect_uri => $c->{redirect_uri} . 'x' )->status_is(400)->json_is( '/error' => 'invalid_grant' );
};

subtest 'a code used twice is refused and the first pair stops working' => sub {
    my $c    = connect_one();
    my $code = fresh_code($c);
    exchange( $c, $code )->status_is(200);
    my %got = map { $_ => $anon->tx->res->json("/$_") } qw( access_token refresh_token );
    exchange( $c, $code )->status_is(400)->json_is( '/error' => 'invalid_grant' )->tap( \&no_store );
    ok !works( $got{access_token} ), 'the access token it bought is dead';
    refresh( $c, $got{refresh_token} )->status_is(400)->json_is( '/error' => 'invalid_grant' );
};

subtest 'a code presented at another tenant\'s host is refused' => sub {
    my $c = connect_one();
    my $code = fresh_code($c);
    token( { grant_type => 'authorization_code', code => $code, redirect_uri => $c->{redirect_uri}, client_id => $c->{client_id}, code_verifier => $v },
        { Host => 'othertenant.localhost' } )->status_is(401)->json_is( '/error' => 'invalid_client' )->tap( \&no_store );
    exchange( $c, $code )->status_is( 200, 'the refusal consumed nothing: it still works at its own tenant' );
};

subtest 'refresh rotates: the new pair works, the old access token does not' => sub {
    my $c = connect_one();
    refresh($c)->status_is(200)->json_like( '/access_token' => qr/^roa_/ )->json_like( '/refresh_token' => qr/^ror_/ )
      ->json_is( '/expires_in' => 3600 )->tap( \&no_store );
    my %new = map { $_ => $anon->tx->res->json("/$_") } qw( access_token refresh_token );
    ok !works( $c->{access_token} ), 'the old access token is dead';
    ok works( $new{access_token} ),  'the new one works';
    refresh( $c, $new{refresh_token} )->status_is(200);
};

subtest 'a retried refresh within 30 seconds gets a working pair and the connection survives' => sub {
    my $c = connect_one();
    refresh($c)->status_is(200);
    my $first_answer = $anon->tx->res->json;
    refresh($c)->status_is(200);
    my $retry = $anon->tx->res->json;
    ok !works( $first_answer->{access_token} ), 'the first answer\'s pair stopped working';
    ok works( $retry->{access_token} ), 'the retry\'s pair works';
    is live_in( grant_of( $c->{refresh_token} ), q{kind = 'access'} ), 1, 'one live access token';
    refresh( $c, $retry->{refresh_token} )->status_is( 200, 'the connection survives' );
};

subtest 'reusing a rotated refresh token is refused and ends the connection' => sub {
    my $c = connect_one();
    refresh($c)->status_is(200);
    my %new = map { $_ => $anon->tx->res->json("/$_") } qw( access_token refresh_token );
    rotated_seconds_ago( $db, $c->{refresh_token}, 30 );
    refresh($c)->status_is(400)->json_is( '/error' => 'invalid_grant' )->tap( \&no_store );
    ok !works( $new{access_token} ), 'the pair it bought is dead';
    refresh( $c, $new{refresh_token} )->status_is(400)->json_is( '/error' => 'invalid_grant' );
    is live_in( grant_of( $c->{refresh_token} ) ), 0, 'nothing in the grant is live';
};

subtest 'two concurrent refreshes: both are answered and exactly one pair is live' => sub {
    my $c     = connect_one();
    my $grant = grant_of( $c->{refresh_token} );
    my @kids;
    for my $n ( 1 .. 2 ) {
        pipe( my $go_r, my $go_w ) or die "pipe: $!";
        pipe( my $out_r, my $out_w ) or die "pipe: $!";
        my $pid = fork // die "fork: $!";
        if ( !$pid ) {
            forget_inherited_handles();
            close $_ for $go_w, $out_r;
            my $t = Test::Mojo->new('Registry');
            scalar <$go_r>;
            my $res = $t->ua->post( '/oauth/token' => $h => form =>
                  { grant_type => 'refresh_token', refresh_token => $c->{refresh_token}, client_id => $c->{client_id} } )->res;
            syswrite $out_w, join( "\t", $res->code, $res->body =~ s/\s+//gr ) . "\n";
            POSIX::_exit(0);
        }
        close $_ for $go_r, $out_w;
        push @kids, { pid => $pid, go => $go_w, out => $out_r };
    }

    # Hold the grant's lock, release both requests, and wait until both are queued behind it.
    my $tx = $db->begin;
    Registry::DAO::OAuthToken->lock_grant( $db, $grant );
    syswrite $_->{go}, "go\n" for @kids;
    my $waiting = 0;
    for ( 1 .. 200 ) {
        $waiting = $db->query( q{SELECT count(*) FROM pg_locks WHERE locktype = 'advisory' AND NOT granted} )->array->[0];
        last if $waiting >= 2;
        select undef, undef, undef, 0.05;
    }
    is $waiting, 2, 'both requests are queued on the grant lock';
    $tx->commit;

    my @answers;
    for my $k (@kids) {
        my $line = readline $k->{out};
        reap( $k->{pid} );
        my ( $code, $body ) = split /\t/, $line // "0\t{}", 2;
        push @answers, { code => $code, json => decode_json($body) };
    }
    is_deeply [ map { $_->{code} } @answers ], [ 200, 200 ], 'both are answered';
    is live_in( $grant, q{kind = 'access'} ), 1, 'one live access token';
    is live_in( $grant, q{kind = 'refresh' AND rotated_at IS NULL} ), 1, 'one live refresh token';
    is scalar( grep { works( $_->{json}{access_token} ) } @answers ), 1, 'exactly one answer\'s pair is live';
};

subtest 'an unsupported grant type is refused' => sub {
    my $c = connect_one();
    for my $g ( 'password', 'client_credentials', '' ) {
        token( { grant_type => $g, client_id => $c->{client_id}, username => 'a', password => 'b' } )
          ->status_is( 400, "refused: '$g'" )->json_is( '/error' => 'unsupported_grant_type' )->tap( \&no_store );
    }
    token( {} )->status_is(400)->json_is( '/error' => 'unsupported_grant_type' );
};

subtest 'public clients: unknown id, a secret and Basic auth are invalid_client' => sub {
    my $c    = connect_one();
    my %form = ( grant_type => 'refresh_token', refresh_token => $c->{refresh_token}, client_id => $c->{client_id} );
    token( { %form, client_id => '00000000-0000-0000-0000-000000000000' } )->status_is(401)->json_is( '/error' => 'invalid_client' )->tap( \&no_store );
    token( { %form, client_id => 'not-a-uuid' } )->status_is(401)->json_is( '/error' => 'invalid_client' );
    token( { %form, client_secret => 'x' } )->status_is(401)->json_is( '/error' => 'invalid_client' );
    token( \%form, { %$h, Authorization => 'Basic ' . Mojo::Util::b64_encode( "$c->{client_id}:x", '' ) } )
      ->status_is(401)->json_is( '/error' => 'invalid_client' )->header_is( 'WWW-Authenticate' => 'Basic realm="oauth"' );
    ok works( $c->{access_token} ), 'none of these changed anything';
};

subtest 'the token endpoint needs no CSRF and is limited to the login tier' => sub {
    my $plain = Test::Mojo->new('Registry');    # no session, no token
    $plain->post_ok( '/oauth/token' => $h => form => { grant_type => 'password' } )->status_is(400);
    $plain->post_ok( $_ => $h => form => { grant_type => 'password' } )->status_is( 403, "needs a token: $_" )
      for '/oauth/token/', '/OAuth/token', '/oauth/%74oken';
    local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 0;
    my $limited = Test::Mojo->new('Registry');
    $limited->post_ok( '/oauth/token' => $h => form => { grant_type => 'password' } )->status_is(400) for 1 .. 10;
    $limited->post_ok( '/oauth/token' => $h => form => { grant_type => 'password' } )->status_is(429);
};

subtest 'a failure after the code is redeemed rolls the redemption back, so the client can retry' => sub {
    my $c    = connect_one();
    my $code = fresh_code($c);
    my $log  = $anon->app->log;
    my $was  = $log->level;
    $log->level('fatal');    # the injected 500 is expected, not noise
    # The token table quietly drops the new row, so the failure is in Perl, not an aborted transaction.
    {
        $db->query( <<~'SQL' );
            CREATE FUNCTION oauth_tokens_refuse() RETURNS trigger LANGUAGE plpgsql AS $fn$
            BEGIN RETURN NULL; END $fn$;
            CREATE TRIGGER oauth_tokens_refuse BEFORE INSERT ON oauth_tokens
                FOR EACH ROW EXECUTE FUNCTION oauth_tokens_refuse();
            SQL
        defer { $db->query('DROP TRIGGER IF EXISTS oauth_tokens_refuse ON oauth_tokens; DROP FUNCTION IF EXISTS oauth_tokens_refuse()') }
        exchange( $c, $code )->status_is(500);
    }
    $log->level($was);
    is $db->query( 'SELECT count(*) FROM oauth_authorization_codes WHERE consumed_at IS NULL AND code_hash = ?', sha256_hex($code) )->array->[0],
      1, 'the code is still unconsumed';
    exchange( $c, $code )->status_is( 200, 'and the retry succeeds' );
};

subtest 'refresh negatives at the endpoint' => sub {
    my ( $c, $other ) = ( connect_one(), connect_one() );
    refresh( $c, $c->{refresh_token} )->status_is(200);    # c's token is rotated; use a fresh one below
    my $d = connect_one();
    token( { grant_type => 'refresh_token', refresh_token => $d->{refresh_token}, client_id => $other->{client_id} } )
      ->status_is(400)->json_is( '/error' => 'invalid_grant' );
    ok works( $d->{access_token} ), 'another client\'s id changed nothing';
    token( { grant_type => 'refresh_token', refresh_token => $d->{refresh_token}, client_id => $d->{client_id} }, { Host => 'othertenant.localhost' } )
      ->status_is(401)->json_is( '/error' => 'invalid_client' );
    ok works( $d->{access_token} ), 'nor did another tenant\'s host';
};

subtest 'a predecessor presented after its successor was exchanged is a reuse, grace or not' => sub {
    my $c = connect_one();
    refresh($c)->status_is(200);
    my $r1 = $anon->tx->res->json('/refresh_token');
    refresh( $c, $r1 )->status_is(200);
    my %p2 = map { $_ => $anon->tx->res->json("/$_") } qw( access_token refresh_token );
    refresh($c)->status_is(400)->json_is( '/error' => 'invalid_grant' );
    ok !works( $p2{access_token} ), 'the grant is revoked';
    is live_in( grant_of( $c->{refresh_token} ) ), 0, 'nothing in it is live';
};

subtest 'a mismatched resource and a missing verifier are invalid_grant' => sub {
    my $c = connect_one();
    exchange( $c, fresh_code($c), resource => 'http://sacp.localhost/other' )->status_is(400)->json_is( '/error' => 'invalid_grant' );
    token( { grant_type => 'authorization_code', code => fresh_code($c), redirect_uri => $c->{redirect_uri}, client_id => $c->{client_id} } )
      ->status_is(400)->json_is( '/error' => 'invalid_grant' );
};

subtest 'the code and the renewed token keep the scopes' => sub {
    my $asked  = 'registry:write registry:read registry:pages';
    my $scopes = sub ($plain) { join ' ', $db->query( 'SELECT scopes FROM oauth_tokens WHERE token_hash = ?', sha256_hex($plain) )->hash->{scopes}->@* };
    for my $of (
        [ admin => $asked,           'write', 'registry:pages registry:read registry:write' ],
        [ admin => 'registry:write', 'write', 'registry:pages registry:read registry:write' ],
        [ admin => $asked,           'read',  'registry:pages registry:read' ],
        [ admin => $asked,           undef,   'registry:pages registry:read' ],
        [ staff => $asked,           'write', 'registry:pages registry:read' ],
    ) {
        my ( $who, $scope, $access, $granted ) = @$of;
        my $c = connected_client( Test::Registry::Mojo->new('Registry'), 'sacp.localhost', $p->{$who}, $scope, $access );
        is $c->{scope}, $granted, "$who, " . ( $access // 'no answer' ) . ': the answer names what was granted';

        # A client cannot get more by asking for it when it renews.
        for my $more ( {}, { scope => $asked, access => 'write' } ) {
            token( { grant_type => 'refresh_token', refresh_token => $c->{refresh_token}, client_id => $c->{client_id}, %$more } )
              ->status_is(200)->json_is( '/scope' => $granted, 'and so does the next' );
            $c->{$_} = $anon->tx->res->json("/$_") for qw( access_token refresh_token );
            is $scopes->( $c->{$_} ), $granted, "which are those of the $_" for qw( access_token refresh_token );
        }
    }

    # Nor when it exchanges the code.
    my $c = connect_one();
    exchange( $c, authorize_code( $admin, 'sacp.localhost', $c->{client_id}, $c->{redirect_uri}, $v, $asked, 'read' ), scope => $asked, access => 'write' )
      ->status_is(200)->json_is( '/scope' => 'registry:pages registry:read', 'the exchange gives what was chosen' );
};

subtest 'an admin who becomes staff loses writing at once' => sub {
    # No tool of Registry asks for the scope yet, so the test plants one.
    my $server = Registry::MCP->server;
    my @shipped = $server->tools->@*;
    defer { $server->tools( \@shipped ) }
    my $written = 0;
    $server->tool( name => 'planted_writer', description => 'Counts its calls.', scopes => ['registry:write'], code => sub { $written++; 'written' } );

    my $writes = sub ($c) { mcp( $anon, 'sacp.localhost', $c->{access_token}, 'tools/call', { name => 'planted_writer', arguments => {} } ); $anon->tx->res->code };
    my $reads  = sub ($c) { mcp( $anon, 'sacp.localhost', $c->{access_token}, 'tools/call', { name => 'waitlists', arguments => {} } ); $anon->tx->res->code };
    my $offers = sub ($c) { scalar grep { $_->{name} eq 'planted_writer' } mcp( $anon, 'sacp.localhost', $c->{access_token}, 'tools/list' )->{result}{tools}->@* };
    my $role   = sub ($to) { $dao->db->query( 'UPDATE registry.tenant_users SET role = ? WHERE tenant_id = ? AND user_id = ?', $to, $tid, $p->{admin}->id ) };
    my $all    = 'registry:pages registry:read registry:write';

    my $reader = connected_client( Test::Registry::Mojo->new('Registry'), 'sacp.localhost', $p->{admin}, $all, 'read' );
    is $writes->($reader), 403, 'an app that was given reading cannot write for an admin';
    is $offers->($reader), 0, 'and is not offered it';

    my $c = connected_client( Test::Registry::Mojo->new('Registry'), 'sacp.localhost', $p->{admin}, $all, 'write' );
    is_deeply [ $writes->($c), $reads->($c), $offers->($c), $written ], [ 200, 200, 1, 1 ], 'one that was given writing can';

    $role->('staff');
    is_deeply [ $writes->($c), $written ], [ 403, 1 ], 'the next call is refused, and nothing ran';
    $anon->header_like( 'WWW-Authenticate' => qr/error="insufficient_scope".*scope="registry:write"/ );
    is_deeply [ $reads->($c), $offers->($c) ], [ 200, 0 ], 'the same token reads, and is not offered writing';
    refresh($c)->status_is(200);
    $c->{$_} = $anon->tx->res->json("/$_") for qw( access_token refresh_token );
    is_deeply [ $writes->($c), $reads->($c), $written ], [ 403, 200, 1 ], 'a renewed one is no way round it';

    $role->('parent');
    is_deeply [ $writes->($c), $reads->($c), $written ], [ 401, 401, 1 ], 'a parent does neither';

    $role->('admin');
    is_deeply [ $writes->($c), $written ], [ 200, 2 ], 'and it writes again once they are an admin';
};

done_testing;
