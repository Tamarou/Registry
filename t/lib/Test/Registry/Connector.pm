# ABOUTME: Test helpers for the Claude connector: ageing a rotation without sleeping, and a tenant with one member of each kind.
# ABOUTME: Test-only, so nothing here reaches lib/.
use 5.42.0;
use warnings;

package Test::Registry::Connector;

use Digest::SHA qw( sha256 sha256_hex );
use MIME::Base64 qw( encode_base64url );
use Mojo::JSON qw( decode_json );
use Mojo::URL;
use DateTime;
use Registry::MCP;
use Test::Registry::Sessions qw( make_session session_offer book_child );
use Test::Registry::AdminData qw( family_with_child paid_booking instalment_row );
use Registry::DAO::WaitlistEntry;
use Test::Registry::Fixtures;
use Exporter 'import';
use Mojo::Pg;
use MCP::Constants qw( PROTOCOL_VERSION META_PROTOCOL_VERSION META_CLIENT_CAPABILITIES );
use Registry::DAO;
use Registry::DAO::OAuthToken;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Test::Registry::Helpers qw( authenticate_as join_tenant );

our @EXPORT_OK = qw( rotated_seconds_ago connector_tenant connected_client authorize_code s256 mcp
    call_with_valid_args tool_names family_seed money_keys );

# Sets the refresh token's rotated_at to now() - $seconds, in the caller's transaction,
# so the DAO's own now() comparison sees exactly that age.
sub rotated_seconds_ago ( $db, $refresh_plaintext, $seconds ) {
    my $token = Registry::DAO::OAuthToken->find( $db, { token_hash => sha256_hex($refresh_plaintext) } )
        or die 'rotated_seconds_ago: no such token';
    $token->update( $db, { rotated_at => \[ q{now() - interval '1 second' * ?}, $seconds ] } );
}

# A provisioned tenant $slug with an admin, a staff member, a staff member who may
# see finances, and a parent. Each has a registry account, a membership here and a
# copy in the tenant's schema, as an invited member has. The first argument is a
# Registry::DAO or a Mojo::Pg::Database; the grant runs on the tenant's own handle.
sub connector_tenant ( $dao, $slug ) {
    my ( $db, $tenant_db );
    if ( $dao isa Registry::DAO ) {
        ( $db, $tenant_db ) = ( $dao->db, undef );
    }
    else {    # a Mojo::Pg::Database
        $db = $dao;
        my $pg = $db->pg;
        my $scoped = Mojo::Pg->new->dsn( $pg->dsn )->username( $pg->username )->password( $pg->password )
            ->search_path( [ $slug, 'public' ] );
        $tenant_db = $scoped->db;
        $tenant_db->{registry_pg} = $scoped;    # the handle owns its Mojo::Pg
    }
    Registry::DAO::Tenant->provision( $db, { name => "Connector $slug", slug => $slug, users => [] } );
    my %member;
    for my $role (qw( admin staff finance_staff parent )) {
        my $type = $role eq 'finance_staff' ? 'staff' : $role;
        my $user = Registry::DAO::User->create( $db, {
            username => "${slug}_$role", name => "\u$role", user_type => $type,
            email => "${slug}_$role\@connector.test",
        } );
        join_tenant( $db, $user, $type, $slug );
        $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $slug, $user->id );
        $member{$role} = $user;
    }
    $tenant_db //= $dao->connect_schema($slug)->db;
    $member{finance_staff}->set_finances( $tenant_db, 1, $member{admin} );
    return { tenant => Registry::DAO::Tenant->find( $db, { slug => $slug } ), %member };
}

sub s256 ($verifier) { encode_base64url( sha256($verifier) ) }

# Approves a connection on the consent screen as the person $t is signed in as, for $scope when it is given, and with the choice
# $access, read or write, when that is; returns the code from the redirect.
sub authorize_code ( $t, $host, $client_id, $redirect_uri, $verifier, $scope = undef, $access = undef ) {
    $t->ua->max_redirects(0);
    $t->post_ok( '/oauth/authorize' => { Host => $host } => form => {
        response_type => 'code', client_id => $client_id, redirect_uri => $redirect_uri,
        code_challenge => s256($verifier), code_challenge_method => 'S256', decision => 'approve',
        defined $scope  ? ( scope  => $scope )  : (),
        defined $access ? ( access => $access ) : (),
    } )->status_is(302);
    return Mojo::URL->new( $t->tx->res->headers->location )->query->param('code');
}

# Registers a client at $host, signs $user in on $t, approves and exchanges, all through the real endpoints. Without
# $scope the app asks for none, as those did that connected when there was one. An admin may choose $access, read or write.
sub connected_client ( $t, $host, $user, $scope = undef, $access = undef ) {
    my $cb = 'https://claude.ai/api/mcp/auth_callback';
    $t->post_ok( '/oauth/register' => { Host => $host } => json => { client_name => 'Claude', redirect_uris => [$cb] } )->status_is(201);
    my $client_id = $t->tx->res->json('/client_id');
    authenticate_as( $t, $user );
    my $verifier = 'v' x 43;
    my $code     = authorize_code( $t, $host, $client_id, $cb, $verifier, $scope, $access );
    $t->post_ok( '/oauth/token' => { Host => $host } => form => {
        grant_type => 'authorization_code', code => $code, redirect_uri => $cb, client_id => $client_id, code_verifier => $verifier,
    } )->status_is(200);
    return { client_id => $client_id, redirect_uri => $cb, map { $_ => $t->tx->res->json("/$_") } qw( access_token refresh_token scope ) };
}

# One current-revision JSON-RPC request to /mcp on $host with $token, as the SDK's routing headers and _meta require.
# Returns the decoded body whatever the status, or what was sent as an event, as an answer that comes later is; the caller
# reads $t->tx->res->code.
sub mcp ( $t, $host, $token, $method, $params = {}, $extra = {} ) {
    my %headers = (
        Host => $host, 'MCP-Protocol-Version' => PROTOCOL_VERSION, 'Mcp-Method' => $method,
        ( defined $token ? ( Authorization => "Bearer $token" ) : () ),
        ( $params->{name} ? ( 'Mcp-Name' => $params->{name} ) : () ), %$extra,
    );
    my $body = {
        jsonrpc => '2.0', id => 1, method => $method,
        params => { %$params, _meta => { META_PROTOCOL_VERSION() => PROTOCOL_VERSION, META_CLIENT_CAPABILITIES() => {} } },
    };
    my $event;
    my $listen = $t->ua->on( start => sub ( $ua, $tx ) { $tx->res->content->on( sse => sub ( $content, $sent = undef ) { $event = $sent->{text} if $sent } ) } );
    $t->post_ok( '/mcp' => \%headers => json => $body );
    $t->ua->unsubscribe( start => $listen );
    return defined $event ? decode_json($event) : $t->tx->res->json;
}

# The name of every tool that a connection with registry:read alone may use, so a tool of figures added later is covered by the
# tests that loop over this. Those that read pages are in t/security/connector-shows-nobody.t.
sub tool_names () { [ map { $_->name } grep { "@{ $_->scopes }" eq 'registry:read' } Registry::MCP->server->tools->@* ] }

# Calls $tool at $host with $token and arguments built from its input schema alone: every property, an enum's first value,
# dates around today, a UUID from %ids{property}. Returns the whole JSON-RPC response.
sub call_with_valid_args ( $t, $host, $token, $tool, %ids ) {
    my ($def) = grep { $_->name eq $tool } Registry::MCP->server->tools->@*;
    my $schema = $def->input_schema // {};
    my $day = sub ($n) { DateTime->now( time_zone => 'America/New_York' )->add( days => $n )->ymd };
    my %arg;
    for my $name ( sort keys %{ $schema->{properties} // {} } ) {
        my $p = $schema->{properties}{$name};
        $arg{$name} = $p->{enum} ? $p->{enum}[0]
            : ( $p->{pattern} // '' ) =~ /\^\\d\{4\}/ ? $day->( $name eq 'from' ? -30 : 30 )
            : exists $ids{$name} ? $ids{$name}
            : die "call_with_valid_args: no value for $tool.$name";
    }
    return mcp( $t, $host, $token, 'tools/call', { name => $tool, arguments => \%arg } );
}

# Keys the money pattern catches that are not money: seat counts, not dollars.
my %NOT_MONEY = map { $_ => 1 } qw( total_capacity );

# Every key at every depth of $data that names money.
sub money_keys ($data) {
    return () unless ref $data eq 'HASH' || ref $data eq 'ARRAY';
    return map { ( ( /revenue|cents|price|potential|currency|amount|total|fee|owed|net|collected|paid|balance/i && !$NOT_MONEY{$_} ? $_ : () ), money_keys( $data->{$_} ) ) } sort keys %$data if ref $data eq 'HASH';
    return map { money_keys($_) } @$data;
}

# Seeds $db with the family a connector tool must never reveal: a child Zephyrine Quillfeather, a parent, an emergency contact and a
# medical note, with the child enrolled in a program named $program with events ahead, waiting for a full class, and owing an instalment.
# Returns { program_id, medical_note, parent, booking, payment }.
sub family_seed ( $db, $program = 'Only In A' ) {
    my $day = sub ($n) { DateTime->now( time_zone => 'America/New_York' )->add( days => $n )->ymd };
    my $note = 'Carries an epinephrine pen for peanuts';
    my ( $parent, $child ) = family_with_child( $db,
        parent_name => 'Quill Parent', parent_email => 'quill.parent@example.test', child_name => 'Zephyrine Quillfeather', birth_date => '2018-03-14',
        child_extra => { medical_info => { -json => { notes => $note } }, emergency_contact => { -json => { name => 'Ottoline Brack', phone => '555-0142' } } } );
    my $project = Test::Registry::Fixtures::create_project( $db, { name => $program, slug => 'only-in-' . lc( $program =~ s/\W+/-/gr ) } );
    my $s = make_session( $db, project_id => $project->id, days => [ $day->(0), $day->(3), $day->(4) ], capacity => 3, waitlist => { kind => 'queue', offer_hold_hours => 24 } );
    my ( $e, $payment ) = paid_booking( $db, $s, session_offer( $db, $s, price_cents => 30000 ), $parent, $child, 12345, ends_at => '2099-01-01T00:00:00Z' );
    instalment_row( $db, $e, $parent, 1, 'pending', due => $day->(20), cents => 10000 );
    instalment_row( $db, $e, $parent, 2, 'failed', due => $day->(-5), cents => 10000 );
    my $full = make_session( $db, name => "$program Full", capacity => 1, waitlist => { kind => 'queue', offer_hold_hours => 24 }, days => [ $day->(5) ] );
    my $v = session_offer( $db, $full );
    my ( $op, $oc ) = family_with_child($db);
    book_child( $db, $full, $v, $op->id, $oc->id );
    Registry::DAO::WaitlistEntry->join( $db, { resource_id => $full->id, family_member_id => $child->id, payer_user_id => $parent->id } );
    return { program_id => $project->id, medical_note => $note, parent => $parent, booking => $e, payment => $payment };
}

1;
