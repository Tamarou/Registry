#!/usr/bin/env perl
# ABOUTME: End to end test of the Claude connector, walked the way claude.ai walks it: discovery, registration, sign-in, consent,
# ABOUTME: PKCE, MCP calls, refresh rotation and revocation. Over HTTP only; the one thing read behind it is the magic link in her email.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Mojo;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( import_all_workflows );
use Test::Registry::SoloVersion qw( accept_solo );
use Test::Registry::Connector qw( connector_tenant s256 );
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::AdminData qw( family_with_child paid_booking );
use Registry::DAO::WaitlistEntry;
use MIME::QuotedPrint qw( decode_qp );
use Email::Sender::Simple;
use Mojo::URL;
use Mojo::Util qw( url_escape );
use DateTime;
use MCP::Client;
use MCP::Constants qw( PROTOCOL_VERSION );

local $ENV{REGISTRY_BASE_DOMAINS}        = 'localhost';
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;

# Setup, behind the HTTP surface: Jordan is the admin of a studio with a booking, a waiting child and an event today.
my $p      = connector_tenant( $dao, 'sacp' );
my $jordan = $p->{admin};
import_all_workflows( $dao->connect_schema('sacp') );    # the dashboard is a workflow, which the studio may run once it has taken Solo
accept_solo( $dao, $p->{tenant} );
{
    my $db      = $dao->connect_schema('sacp')->db;
    my $today   = DateTime->now( time_zone => 'America/New_York' )->ymd;
    my $session = make_session( $db, time_zone => 'America/New_York', days => [$today], capacity => 1, waitlist => { kind => 'queue', offer_hold_hours => 24 } );
    my ( $parent, $child ) = family_with_child( $db, child_name => 'Overview Kid' );
    paid_booking( $db, $session, session_offer( $db, $session ), $parent, $child, 25000, ends_at => '2099-01-01T00:00:00Z' );
    my ( $wp, $wc ) = family_with_child( $db, child_name => 'Waiting Kid' );
    Registry::DAO::WaitlistEntry->join( $db, { resource_id => $session->id, family_member_id => $wc->id, payer_user_id => $wp->id } );
}

my $callback = 'https://claude.ai/api/mcp/auth_callback';
my $verifier = join '', map { ( 'a' .. 'z', 'A' .. 'Z', 0 .. 9 )[ rand 62 ] } 1 .. 64;
my $state    = 'state-' . int rand 1e9;

# claude.ai follows each discovered URL; so do we, by its path, with its host as the Host header.
sub at ($url) { my $u = Mojo::URL->new($url); ( $u->path_query, { Host => $u->host_port } ) }

my $claude = Test::Registry::Mojo->new('Registry');    # claude.ai's server side: no cookies matter here
$claude->ua->max_redirects(0);
my ( $phone, $laptop ) = map { my $t = Test::Registry::Mojo->new('Registry'); $t->ua->max_redirects(0); $t } 1 .. 2;

my ( $mcp_url, $metadata_url, $as_url, $registration, $authorization_endpoint, $token_endpoint, $revocation_endpoint, $client_id );
my ( $authorize_url, $login_url, $code, $access, $refresh );

my $legacy = { jsonrpc => '2.0', id => 1, method => 'initialize',
    params => { protocolVersion => '2025-11-25', capabilities => {}, clientInfo => { name => 'claude-ai', version => '0.1.0' } } };

subtest 'an unauthenticated MCP request gets 401 with resource_metadata' => sub {
    $claude->post_ok( '/mcp' => { Host => 'sacp.localhost', Accept => 'application/json, text/event-stream' } => json => $legacy )->status_is(401);
    my ($url) = $claude->tx->res->headers->www_authenticate =~ /resource_metadata="([^"]+)"/;
    ok $url, 'the challenge names the metadata document' or BAIL_OUT('no resource_metadata');
    $metadata_url = $url;
    $mcp_url      = 'http://sacp.localhost/mcp';
};

subtest 'protected-resource metadata names the authorization server' => sub {
    $claude->get_ok( at($metadata_url) )->status_is(200)->json_is( '/resource' => $mcp_url );
    $as_url = $claude->tx->res->json('/authorization_servers/0');
    like $as_url, qr{^http://sacp\.localhost}, 'the authorization server is this studio';
};

subtest 'authorization-server metadata offers S256, registration and revocation' => sub {
    $claude->get_ok( at("$as_url/.well-known/oauth-authorization-server") )->status_is(200)
      ->json_is( '/code_challenge_methods_supported' => ['S256'] );
    my $doc = $claude->tx->res->json;
    ( $registration, $authorization_endpoint, $token_endpoint, $revocation_endpoint ) =
      @$doc{qw( registration_endpoint authorization_endpoint token_endpoint revocation_endpoint )};
    ok $_, 'has one' for $registration, $authorization_endpoint, $token_endpoint, $revocation_endpoint;
};

subtest 'dynamic registration returns a public client' => sub {
    my ( $path, $h ) = at($registration);
    $claude->post_ok( $path => $h => json => { client_name => 'Claude', redirect_uris => [$callback],
        grant_types => [qw( authorization_code refresh_token )], response_types => ['code'], token_endpoint_auth_method => 'none' } )
      ->status_is(201)->json_is( '/token_endpoint_auth_method' => 'none' )->json_is( '/redirect_uris' => [$callback] );
    $client_id = $claude->tx->res->json('/client_id');
    ok $client_id, 'a client id';
    ok !defined $claude->tx->res->json('/client_secret'), 'and no secret';
};

subtest 'authorize sends Jordan to login with return_to' => sub {
    $authorize_url = Mojo::URL->new($authorization_endpoint)->query( [
        response_type => 'code', client_id => $client_id, redirect_uri => $callback, state => $state,
        code_challenge => s256($verifier), code_challenge_method => 'S256', resource => $mcp_url,
    ] )->to_string;
    my ( $path, $h ) = at($authorize_url);
    $phone->get_ok( $path => $h )->status_is(302);
    $login_url = $phone->tx->res->headers->location;
    like $login_url, qr{^/auth/login\?return_to=}, 'to the login page';
    is Mojo::URL->new($login_url)->query->param('return_to'), $path, 'carrying the authorize request';
};

my $link;
subtest 'she signs in by magic link and lands back on authorize' => sub {
    my $h = { Host => 'sacp.localhost' };
    $phone->get_ok( $login_url => $h )->status_is(200);
    my $transport = Email::Sender::Simple->default_transport;
    $transport->clear_deliveries;
    $phone->post_ok( '/auth/magic/request' => $h => form => { email => $jordan->email } )->status_is(200);
    my $hash = $phone->tx->res->dom->at('#poll-target')->attr('data-token-hash');
    ok $hash, 'the page polls for her link';
    my @mail = $transport->deliveries;
    is scalar @mail, 1, 'one email';
    my $body = decode_qp( $mail[0]{email}->as_string );
    ($link) = $body =~ m{(https?://\S*?/auth/magic/[A-Za-z0-9_-]+)};
    ok $link, 'the email holds a magic link' or return;

    # Her phone's browser opens the link; the laptop that asked completes the sign-in.
    $laptop->get_ok( at($link) )->status_is(200);
    $phone->post_ok( "/auth/magic/poll/$hash/complete" => $h )->status_is(302);
    my $to = $phone->tx->res->headers->location;
    is $to, Mojo::URL->new($login_url)->query->param('return_to'), 'back to the authorize request';
    $phone->get_ok( $to => $h )->status_is(200);
};

subtest "consent shows Registry's tenant and her name" => sub {
    $phone->text_like( '[data-test=consent-tenant]' => qr/Connector sacp/ )
      ->text_like( '[data-test=consent-client]' => qr/Claude \(unverified/ )
      ->content_like( qr/\Q@{[ $jordan->name ]}\E/ )->content_like( qr/\Q@{[ $jordan->email ]}\E/ );
};

subtest 'she approves and the redirect carries a code and the state' => sub {
    my %fields = map { $_->attr('name') => $_->attr('value') } $phone->tx->res->dom->find('form[action="/oauth/authorize"] input[type=hidden]')->each;
    is $fields{state}, $state, 'the form carries the state';
    $phone->post_ok( '/oauth/authorize' => { Host => 'sacp.localhost' } => form => { %fields, decision => 'approve' } )->status_is(302);
    my $to = Mojo::URL->new( $phone->tx->res->headers->location );
    like $to->to_string, qr{^\Q$callback\E\?}, 'to claude.ai\'s callback';
    is $to->query->param('state'), $state, 'with the state';
    $code = $to->query->param('code');
    ok $code, 'and a code';
};

subtest 'the code and the PKCE verifier buy a token pair' => sub {
    my ( $path, $h ) = at($token_endpoint);
    $claude->post_ok( $path => $h => form => { grant_type => 'authorization_code', code => $code, redirect_uri => $callback,
        client_id => $client_id, code_verifier => $verifier, resource => $mcp_url } )
      ->status_is(200)->json_is( '/token_type' => 'Bearer' );
    ( $access, $refresh ) = map { $claude->tx->res->json("/$_") } qw( access_token refresh_token );
    ok $access && $refresh, 'an access and a refresh token';
};

# The dashboard as Jordan reads it in her signed-in browser: each stat card's number, keyed by its heading.
sub dashboard () {
    my $h = { Host => 'sacp.localhost' };    # a redirect would drop the Host header, so each hop is followed by hand
    my $path = '/admin/dashboard';
    for ( 1 .. 5 ) {
        $phone->get_ok( $path => $h );
        last unless $phone->tx->res->is_redirect;
        $path = Mojo::URL->new( $phone->tx->res->headers->location )->path_query;
    }
    $phone->status_is(200);
    my %card = map { $_->at('h3')->text => [ $_->find('.stat-value')->map( sub { $_->text } )->each ] } $phone->tx->res->dom->find('.stat-details')->each;
    my ($pending) = $phone->tx->res->dom->at('#approval-queue .badge')->text =~ /(\d+) pending/;
    return ( \%card, $pending );
}

my $mcp = { Host => 'sacp.localhost', Accept => 'application/json, text/event-stream' };

subtest 'initialize, tools/list and tools/call as a 2025-11-25 client' => sub {
    my %auth = ( %$mcp, Authorization => "Bearer $access" );
    $claude->post_ok( '/mcp' => \%auth => json => $legacy )->status_is(200);
    is $claude->tx->res->json('/result/protocolVersion'), '2025-11-25', 'it answers in the client\'s revision';
    ok $claude->tx->res->json('/result/serverInfo'), 'with its server info';

    my %next = ( %auth, 'MCP-Protocol-Version' => '2025-11-25' );
    $claude->post_ok( '/mcp' => \%next => json => { jsonrpc => '2.0', method => 'notifications/initialized' } )->status_is(202);

    $claude->post_ok( '/mcp' => \%next => json => { jsonrpc => '2.0', id => 2, method => 'tools/list' } )->status_is(200);
    my @names = sort map { $_->{name} } $claude->tx->res->json('/result/tools')->@*;
    is_deeply \@names, [ sort qw( tenant_overview revenue_summary outstanding_instalments booked_revenue capacity_and_pricing
        list_programs get_program enrollment_trends waitlists upcoming_events ) ], 'ten tools for Jordan, who may see the money';

    $claude->post_ok( '/mcp' => \%next => json => { jsonrpc => '2.0', id => 3, method => 'tools/call', params => { name => 'tenant_overview', arguments => {} } } )
      ->status_is(200);
    my $got = $claude->tx->res->json('/result/structuredContent');
    my ( $card, $pending ) = dashboard();
    is_deeply [ map { $card->{$_}[0] } 'Active Enrollments', 'Active Programs', 'Waitlist Entries', "Today's Events" ],
      [ @$got{qw( active_enrollments active_programs waitlist_entries todays_events )} ], 'the dashboard\'s counts';
    is $pending, $got->{pending_requests}, 'and its pending requests';
    is_deeply $card->{'Monthly Revenue'}, [ map { sprintf '%s %.2f', $_->{currency}, $_->{cents} / 100 } $got->{monthly_revenue}->@* ], 'and its revenue';
    ok $got->{active_enrollments} && $got->{waitlist_entries} && $got->{todays_events}, 'none of them is an empty zero';
};

subtest 'the same calls as a current-revision client' => sub {
    my $client = MCP::Client->new( ua => $claude->ua, url => Mojo::URL->new('/mcp'), headers => { Host => 'sacp.localhost', Authorization => "Bearer $access" } );
    my $found  = $client->discover;
    is $found->{_meta}{'io.modelcontextprotocol/serverInfo'}{name}, 'Registry', 'server/discover names the server';
    is_deeply $found->{supportedVersions}, [PROTOCOL_VERSION], 'and the revision it speaks';
    is scalar $client->list_tools->{tools}->@*, 10, 'tools/list shows ten tools';
    my $result = $client->call_tool( tenant_overview => {} );
    ok !$result->{isError}, 'tools/call answers';
    my ( $card, $pending ) = dashboard();
    is $result->{structuredContent}{active_enrollments}, $card->{'Active Enrollments'}[0], 'with the dashboard\'s numbers';
};

my ( $new_access, $new_refresh );
subtest 'refresh rotates, the old access token stops working and the new one works' => sub {
    my ( $path, $h ) = at($token_endpoint);
    $claude->post_ok( $path => $h => form => { grant_type => 'refresh_token', refresh_token => $refresh, client_id => $client_id } )->status_is(200);
    ( $new_access, $new_refresh ) = map { $claude->tx->res->json("/$_") } qw( access_token refresh_token );
    ok $new_access && $new_refresh, 'a new pair';
    isnt $new_refresh, $refresh, 'the refresh token rotated';
    $claude->post_ok( '/mcp' => { %$mcp, Authorization => "Bearer $access", 'MCP-Protocol-Version' => '2025-11-25' } => json => { jsonrpc => '2.0', id => 4, method => 'tools/list' } )->status_is(401);
    $claude->post_ok( '/mcp' => { %$mcp, Authorization => "Bearer $new_access", 'MCP-Protocol-Version' => '2025-11-25' } => json => { jsonrpc => '2.0', id => 5, method => 'tools/list' } )->status_is(200);
};

subtest 'revoke ends the connection: /mcp answers 401 and /admin/connections lists nothing' => sub {
    my ( $path, $h ) = at($revocation_endpoint);
    $phone->get_ok( '/admin/connections' => { Host => 'sacp.localhost' } )->status_is(200)->text_like( '.admin-table td strong' => qr/Claude/ );
    $claude->post_ok( $path => $h => form => { token => $new_refresh, client_id => $client_id } )->status_is(200);
    $claude->post_ok( '/mcp' => { %$mcp, Authorization => "Bearer $new_access", 'MCP-Protocol-Version' => '2025-11-25' } => json => { jsonrpc => '2.0', id => 6, method => 'tools/list' } )->status_is(401);
    $phone->get_ok( '/admin/connections' => { Host => 'sacp.localhost' } )->status_is(200)->content_like(qr/No apps are connected/)
      ->element_exists_not('.admin-table');
};

done_testing;
