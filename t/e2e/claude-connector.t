#!/usr/bin/env perl
# ABOUTME: End to end test of the Claude connector, walked the way claude.ai walks it: discovery, registration, sign-in, consent,
# ABOUTME: PKCE, MCP calls, refresh rotation and revocation. Over HTTP only; the one thing read behind it is the magic link in her email.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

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
use Test::Registry::AdminData qw( family_with_child paid_booking pending_request );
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

# Setup, behind the HTTP surface: Jordan is the admin of a studio with a booking, a request waiting for her, a waiting child and an event today.
my $p      = connector_tenant( $dao, 'sacp' );
my $jordan = $p->{admin};
import_all_workflows( $dao->connect_schema('sacp'), rights => 0 );    # the dashboard is a workflow, which the studio may run once it has taken Solo
accept_solo( $dao, $p->{tenant} );
{
    my $db      = $dao->connect_schema('sacp')->db;
    my $today   = DateTime->now( time_zone => 'America/New_York' )->ymd;
    my $session = make_session( $db, time_zone => 'America/New_York', days => [$today], capacity => 1, waitlist => { kind => 'queue', offer_hold_hours => 24 } );
    my ( $parent, $child ) = family_with_child( $db, child_name => 'Overview Kid' );
    my ($booking) = paid_booking( $db, $session, session_offer( $db, $session ), $parent, $child, 25000, ends_at => '2099-01-01T00:00:00Z' );
    pending_request( $db, $booking, $parent );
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
my ( $laptop, $phone ) = map { my $t = Test::Registry::Mojo->new('Registry'); $t->ua->max_redirects(0); $t } 1 .. 2;

my $mcp;
my ( $mcp_path, $mcp_host, $mcp_url, $metadata_url, $as_url, $registration, $authorization_endpoint, $token_endpoint, $revocation_endpoint, $client_id, @scopes );
my ( $authorize_url, $login_url, $code, $access, $refresh, $legacy_names, $legacy_overview );

my $legacy = { jsonrpc => '2.0', id => 1, method => 'initialize',
    params => { protocolVersion => '2025-11-25', capabilities => {}, clientInfo => { name => 'claude-ai', version => '0.1.0' } } };

subtest 'an unauthenticated MCP request gets 401 with resource_metadata' => sub {
    $claude->post_ok( '/mcp' => { Host => 'sacp.localhost', Accept => 'application/json, text/event-stream' } => json => $legacy )->status_is(401);
    my ($url) = $claude->tx->res->headers->www_authenticate =~ /resource_metadata="([^"]+)"/;
    ok $url, 'the challenge names the metadata document' or BAIL_OUT('no resource_metadata');
    $metadata_url = $url;
};

subtest 'protected-resource metadata names the authorization server' => sub {
    $claude->get_ok( at($metadata_url) )->status_is(200)->json_is( '/resource' => 'http://sacp.localhost/mcp' );
    $mcp_url = $claude->tx->res->json('/resource');
    ( $mcp_path, $mcp_host ) = at($mcp_url);
    $mcp = { %$mcp_host, Accept => 'application/json, text/event-stream' };
    $as_url = $claude->tx->res->json('/authorization_servers/0');
    like $as_url, qr{^http://sacp\.localhost}, 'the authorization server is this studio';
};

subtest 'authorization-server metadata offers S256, registration and revocation' => sub {
    $claude->get_ok( at("$as_url/.well-known/oauth-authorization-server") )->status_is(200)
      ->json_is( '/code_challenge_methods_supported' => ['S256'] );
    my $doc = $claude->tx->res->json;
    ( $registration, $authorization_endpoint, $token_endpoint, $revocation_endpoint ) =
      @$doc{qw( registration_endpoint authorization_endpoint token_endpoint revocation_endpoint )};
    @scopes = $doc->{scopes_supported}->@*;
    is_deeply \@scopes, [qw( registry:pages registry:read registry:write )], 'and the scopes there are';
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
        code_challenge => s256($verifier), code_challenge_method => 'S256', resource => $mcp_url, scope => "@scopes",
    ] )->to_string;
    my ( $path, $h ) = at($authorize_url);
    $laptop->get_ok( $path => $h )->status_is(302);
    $login_url = $laptop->tx->res->headers->location;
    like $login_url, qr{^/auth/login\?return_to=}, 'to the login page';
    is Mojo::URL->new($login_url)->query->param('return_to'), $path, 'carrying the authorize request';
};

my $link;
subtest 'she signs in by magic link and lands back on authorize' => sub {
    my $h = { Host => 'sacp.localhost' };
    $laptop->get_ok( $login_url => $h )->status_is(200);
    my $transport = Email::Sender::Simple->default_transport;
    $transport->clear_deliveries;
    $laptop->post_ok( '/auth/magic/request' => $h => form => { email => $jordan->email } )->status_is(200);
    my @mail = $transport->deliveries;
    is scalar @mail, 1, 'one email';
    my $body = decode_qp( $mail[0]{email}->as_string );
    ($link) = $body =~ m{(https?://\S*?/auth/magic/[A-Za-z0-9_-]+)};
    ok $link, 'the email holds a magic link' or return;

    # Her phone opens the link, which changes nothing; she types the mail's code on the laptop.
    my ( $opened, $phone_host ) = at($link);
    $phone->get_ok( $opened => $phone_host )->status_is(200);
    my ($mailed) = $body =~ /^\s*(\d{6})\s*$/m;
    $laptop->post_ok( '/auth/magic/code' => $h => form => { code => $mailed } )->status_is(302);
    my $to = $laptop->tx->res->headers->location;
    is $to, Mojo::URL->new($login_url)->query->param('return_to'), 'back to the authorize request';
    $laptop->get_ok( $to => $h )->status_is(200);
};

subtest "consent shows Registry's tenant and her name" => sub {
    $laptop->text_like( '[data-test=consent-tenant]' => qr/Connector sacp/ )
      ->text_like( '[data-test=consent-client]' => qr/Claude \(unverified/ )
      ->text_like( '.card li:last-child' => qr/\ARead the pages you can open here/ )
      ->content_like( qr/\Q@{[ $jordan->name ]}\E/ )->content_like( qr/\Q@{[ $jordan->email ]}\E/ )
      ->element_count_is( 'input[type=radio][name=access]' => 2 )->element_exists_not( 'input[type=radio][checked]', 'and asks her whether it may make changes' );
};

subtest 'she approves and the redirect carries a code and the state' => sub {
    my %fields = map { $_->attr('name') => $_->attr('value') } $laptop->tx->res->dom->find('form[action="/oauth/authorize"] input[type=hidden]')->each;
    is $fields{state}, $state, 'the form carries the state';
    $laptop->post_ok( '/oauth/authorize' => { Host => 'sacp.localhost' } => form => { %fields, access => 'read', decision => 'approve' } )->status_is(302);
    my $to = Mojo::URL->new( $laptop->tx->res->headers->location );
    like $to->to_string, qr{^\Q$callback\E\?}, 'to claude.ai\'s callback';
    is $to->query->param('state'), $state, 'with the state';
    $code = $to->query->param('code');
    ok $code, 'and a code';
};

subtest 'the code and the PKCE verifier buy a token pair' => sub {
    my ( $path, $h ) = at($token_endpoint);
    $claude->post_ok( $path => $h => form => { grant_type => 'authorization_code', code => $code, redirect_uri => $callback,
        client_id => $client_id, code_verifier => $verifier, resource => $mcp_url } )
      ->status_is(200)->json_is( '/token_type' => 'Bearer' )->json_is( '/scope' => 'registry:pages registry:read', 'for reading, as she chose' );
    ( $access, $refresh ) = map { $claude->tx->res->json("/$_") } qw( access_token refresh_token );
    ok $access && $refresh, 'an access and a refresh token';
};

# The dashboard as Jordan reads it in her signed-in browser: each stat card's number, keyed by its heading.
sub dashboard () {
    my $h = { Host => 'sacp.localhost' };    # a redirect would drop the Host header, so each hop is followed by hand
    my $path = '/admin-dashboard';
    for ( 1 .. 5 ) {
        $laptop->get_ok( $path => $h );
        last unless $laptop->tx->res->is_redirect;
        $path = Mojo::URL->new( $laptop->tx->res->headers->location )->path_query;
    }
    $laptop->status_is(200);
    my %card = map { $_->at('h3')->text => [ $_->find('.stat-value')->map( sub { $_->text } )->each ] } $laptop->tx->res->dom->find('.stat-details')->each;
    my ($pending) = $laptop->tx->res->dom->at('#approval-queue .badge')->text =~ /(\d+) pending/;
    return ( \%card, $pending );
}


subtest 'initialize, tools/list and tools/call as a 2025-11-25 client' => sub {
    my %auth = ( %$mcp, Authorization => "Bearer $access" );
    $claude->post_ok( $mcp_path => \%auth => json => $legacy )->status_is(200);
    is $claude->tx->res->json('/result/protocolVersion'), '2025-11-25', 'it answers in the client\'s revision';
    ok $claude->tx->res->json('/result/serverInfo'), 'with its server info';

    my %next = ( %auth, 'MCP-Protocol-Version' => '2025-11-25' );
    $claude->post_ok( $mcp_path => \%next => json => { jsonrpc => '2.0', method => 'notifications/initialized' } )->status_is(202);

    $claude->post_ok( $mcp_path => \%next => json => { jsonrpc => '2.0', id => 2, method => 'tools/list' } )->status_is(200);
    my @names = sort map { $_->{name} } $claude->tx->res->json('/result/tools')->@*;
    is_deeply \@names, [ sort qw( tenant_overview revenue_summary outstanding_instalments booked_revenue capacity_and_pricing
        list_programs get_program enrollment_trends waitlists upcoming_events list_workflows read_page run_status ) ],
        'for Jordan, who may see the money, the ten tools of figures and the three that read pages and runs';

    $claude->post_ok( $mcp_path => \%next => json => { jsonrpc => '2.0', id => 3, method => 'tools/call', params => { name => 'tenant_overview', arguments => {} } } )
      ->status_is(200);
    my $got = $claude->tx->res->json('/result/structuredContent');
    my ( $card, $pending ) = dashboard();
    is_deeply [ map { $card->{$_}[0] } 'Active Enrollments', 'Active Programs', 'Waitlist Entries', "Today's Events" ],
      [ @$got{qw( active_enrollments active_programs waitlist_entries todays_events )} ], 'the dashboard\'s counts';
    is $pending, $got->{pending_requests}, 'and its pending requests';
    is $got->{pending_requests}, 1, 'the one that was seeded';
    is_deeply $card->{'Monthly Revenue'}, [ map { sprintf '%s %.2f', $_->{currency}, $_->{cents} / 100 } $got->{monthly_revenue}->@* ], 'and its revenue';
    is_deeply $got->{monthly_revenue}, [ { currency => 'USD', cents => 25000 } ], 'the seeded payment is this month\'s revenue';
    ok $got->{active_enrollments} && $got->{waitlist_entries} && $got->{todays_events}, 'none of them is an empty zero';

    # She asks what is on her dashboard, which waits for her with a child's booking and another in line.
    $claude->post_ok( $mcp_path => \%next => json => { jsonrpc => '2.0', id => 7, method => 'tools/call', params => { name => 'list_workflows', arguments => {} } } )->status_is(200);
    my ($page) = grep { $_->{name} eq 'Admin Dashboard' } $claude->tx->res->json('/result/structuredContent/workflows')->@*;
    $claude->post_ok( $mcp_path => \%next => json => { jsonrpc => '2.0', id => 8, method => 'tools/call', params => { name => 'read_page', arguments => { page => $page->{slug} } } } )
      ->status_is(200);
    my $text = $claude->tx->res->json('/result/structuredContent/text');
    like $text, qr/^### Active Enrollments\n$card->{'Active Enrollments'}[0]$/m, 'the page has the numbers of the dashboard';
    like $text, qr/^\[hidden: a person's details\]$/m, 'says where it leaves somebody out';
    unlike $claude->tx->res->body, qr/Overview Kid|Waiting Kid/, 'and names no child';
    $laptop->content_like( qr/Overview Kid/, 'whom the browser shows' );

    ($legacy_names, $legacy_overview) = ( \@names, $got );
};

subtest 'the same calls as a current-revision client' => sub {
    my $client = MCP::Client->new( ua => $claude->ua, url => Mojo::URL->new($mcp_path), headers => { %$mcp_host, Authorization => "Bearer $access" } );
    my $found  = $client->discover;
    is $found->{_meta}{'io.modelcontextprotocol/serverInfo'}{name}, 'Registry', 'server/discover names the server';
    is_deeply $found->{supportedVersions}, [PROTOCOL_VERSION], 'and the revision it speaks';
    is_deeply [ sort map { $_->{name} } $client->list_tools->{tools}->@* ], $legacy_names, 'tools/list shows the same tools';
    my $result = $client->call_tool( tenant_overview => {} );
    ok !$result->{isError}, 'tools/call answers';
    is_deeply $result->{structuredContent}, $legacy_overview, 'with the same numbers, which are the dashboard\'s';
};

my ( $new_access, $new_refresh );
subtest 'refresh rotates, the old access token stops working and the new one works' => sub {
    my ( $path, $h ) = at($token_endpoint);
    $claude->post_ok( $path => $h => form => { grant_type => 'refresh_token', refresh_token => $refresh, client_id => $client_id } )->status_is(200);
    ( $new_access, $new_refresh ) = map { $claude->tx->res->json("/$_") } qw( access_token refresh_token );
    ok $new_access && $new_refresh, 'a new pair';
    isnt $new_refresh, $refresh, 'the refresh token rotated';
    $claude->post_ok( $mcp_path => { %$mcp, Authorization => "Bearer $access", 'MCP-Protocol-Version' => '2025-11-25' } => json => { jsonrpc => '2.0', id => 4, method => 'tools/list' } )->status_is(401);
    $claude->post_ok( $mcp_path => { %$mcp, Authorization => "Bearer $new_access", 'MCP-Protocol-Version' => '2025-11-25' } => json => { jsonrpc => '2.0', id => 5, method => 'tools/list' } )->status_is(200);
    is scalar $claude->tx->res->json('/result/tools')->@*, 13, 'and offers what it did';
};

subtest 'revoke ends the connection: /mcp answers 401 and /admin/connections lists nothing' => sub {
    my ( $path, $h ) = at($revocation_endpoint);
    $laptop->get_ok( '/admin/connections' => { Host => 'sacp.localhost' } )->status_is(200)->text_like( '.admin-table td strong' => qr/Claude/ );
    $claude->post_ok( $path => $h => form => { token => $new_refresh, client_id => $client_id } )->status_is(200);
    $claude->post_ok( $mcp_path => { %$mcp, Authorization => "Bearer $new_access", 'MCP-Protocol-Version' => '2025-11-25' } => json => { jsonrpc => '2.0', id => 6, method => 'tools/list' } )->status_is(401);
    $laptop->get_ok( '/admin/connections' => { Host => 'sacp.localhost' } )->status_is(200)->content_like(qr/No apps are connected/)
      ->element_exists_not('.admin-table');
};

done_testing;
