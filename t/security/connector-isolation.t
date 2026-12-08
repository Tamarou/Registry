#!/usr/bin/env perl
# ABOUTME: Proves a connector call stays in the tenant its host names: no tool shows another tenant's data, tokens do not cross, and no tool takes a tenant.
# ABOUTME: Tenant A holds a program 'Only In A' with an enrolment, a waitlist and owed instalments; tenant B is empty; plain staff see no money field.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Connector qw( connector_tenant connected_client mcp call_with_valid_args tool_names family_seed money_keys );
use Mojo::JSON qw( encode_json decode_json );
use Registry;
use Registry::MCP;
use Registry::MCP::Tools;
use Registry::DAO::TenantDomain;
use Test::Registry::Fixtures;
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::AdminData qw( family_with_child paid_booking instalment_row );
use Registry::DAO::WaitlistEntry;
use DateTime;

local $ENV{REGISTRY_BASE_DOMAINS}        = 'localhost';
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;
my $a    = connector_tenant( $dao, 'isoa' );
my $b    = connector_tenant( $dao, 'isob' );
my $seed = family_seed( $dao->connect_schema('isoa')->db );

# B holds its own, smaller studio: one program, one paid booking, an instalment owed and a child waiting.
my $bdb = $dao->connect_schema('isob')->db;
my $b_program = Test::Registry::Fixtures::create_project( $bdb, { name => 'Only In B', slug => 'only-in-b' } );
my $b_session = make_session( $bdb, name => 'Only In B', project_id => $b_program->id, capacity => 4,
    days => [ map { DateTime->now( time_zone => 'America/New_York' )->add( days => $_ )->ymd } 0, 3 ] );
my $b_later = make_session( $bdb, name => 'Only In B', project_id => $b_program->id, capacity => 4, days => [ DateTime->now( time_zone => 'America/New_York' )->add( days => 5 )->ymd ],
    waitlist => { kind => 'queue', offer_hold_hours => 24 } );
session_offer( $bdb, $b_later );
{
    my ( $pay, $kid ) = family_with_child($bdb);
    my ($e) = paid_booking( $bdb, $b_session, session_offer( $bdb, $b_session, price_cents => 5000 ), $pay, $kid, 5000, ends_at => '2099-01-01T00:00:00Z' );
    instalment_row( $bdb, $e, $pay, 1, 'pending', due => DateTime->now( time_zone => 'America/New_York' )->add( days => 20 )->ymd, cents => 7777 );
    my ( $wp, $wk ) = family_with_child($bdb);
    Registry::DAO::WaitlistEntry->join( $bdb, { resource_id => $b_later->id, family_member_id => $wk->id, payer_user_id => $wp->id } );
}
# What B's call to each tool must show, so every call at B is shown to have read B.
my %b_sees = (
    tenant_overview         => [qr/"active_enrollments":1/],
    revenue_summary         => [qr/"cents":5000/],
    outstanding_instalments => [qr/"cents":7777/],
    booked_revenue          => [ qr/Only In B/, qr/"cents":7777/ ],
    capacity_and_pricing    => [qr/Only In B/],
    list_programs           => [qr/Only In B/],
    get_program             => [qr/Only In B/],
    enrollment_trends       => [qr/"data":\[1\]/],
    waitlists               => [ qr/Only In B/, qr/"waiting":1/ ],
    upcoming_events         => [qr/Only In B/],
);
my ( $ha, $hb ) = ( 'isoa.localhost', 'isob.localhost' );
my $m = Test::Registry::Mojo->new('Registry');
$m->ua->max_redirects(0);
sub connect_as ( $user, $host ) { connected_client( Test::Registry::Mojo->new('Registry'), $host, $user )->{access_token} }
my ( $a_fin, $b_fin, $a_staff, $b_staff ) = ( connect_as( $a->{finance_staff}, $ha ), connect_as( $b->{finance_staff}, $hb ), connect_as( $a->{staff}, $ha ), connect_as( $b->{staff}, $hb ) );
sub call_tool ( $host, $token, $tool, $program_id = $seed->{program_id} ) { call_with_valid_args( $m, $host, $token, $tool, program_id => $program_id ) }

for my $tool ( tool_names()->@* ) {
    subtest "$tool at tenant B never shows tenant A's data" => sub {
        my $at_a = encode_json( call_tool( $ha, $a_fin, $tool ) );
        my $rb   = call_tool( $hb, $b_fin, $tool, $b_program->id );
        my $at_b = encode_json($rb);
        ok $rb->{result} && !$rb->{result}{isError}, 'the call at B succeeded' or diag $at_b;
        like $at_b, $_, "and it read B ($_)" for ( $b_sees{$tool} // [] )->@*;
        ok exists $b_sees{$tool}, 'with a statement of what B shows';
        isnt $at_b, $at_a, 'what A holds is not what B answers';
        unlike $at_b, qr/Only In A/i, 'no program of A';
        unlike $at_b, qr/\Q$seed->{program_id}\E/, 'nor its id';
    };
}

subtest 'asking B for A\'s program says there is none' => sub {
    my $r = call_tool( $hb, $b_fin, 'get_program', $seed->{program_id} );
    ok $r->{result}{isError}, 'refused';
    is $r->{result}{content}[0]{text}, 'No program with that id in this studio.', 'in the one sentence, saying nothing of A';
};

subtest 'a token from tenant A is refused at tenant B and at B\'s custom domain' => sub {
    my $reg = $dao->db;
    $reg->insert( 'tenant_domains', { tenant_id => $b->{tenant}->id, domain => 'studio-b.example', status => 'pending' } );
    my $td = Registry::DAO::TenantDomain->find_by_domain( $reg, 'studio-b.example' );
    $td->mark_verified($reg);
    $td->set_primary($reg);
    for my $host ( $hb, 'studio-b.example' ) {
        for my $token ( $a_fin, $a_staff ) {
            mcp( $m, $host, $token, 'tools/call', { name => 'list_programs', arguments => {} } );
            is $m->tx->res->code, 401, "refused at $host";
            unlike $m->tx->res->body, qr/Only In A/, 'and says nothing of A';
        }
    }
    for my $host ( $hb, 'studio-b.example' ) {
        mcp( $m, $host, $b_fin, 'tools/call', { name => 'list_programs', arguments => { range => 'all' } } );
        is $m->tx->res->code, 200, "while B's own token works at $host";
        like $m->tx->res->body, qr/Only In B/, 'and reads B';
    }
};

subtest 'X-As-Tenant naming A, with B\'s token at B, still reads B' => sub {
    for my $tool (qw( tenant_overview list_programs waitlists )) {
        my $plain = encode_json( mcp( $m, $hb, $b_fin, 'tools/call', { name => $tool, arguments => {} } ) );
        my $r = mcp( $m, $hb, $b_fin, 'tools/call', { name => $tool, arguments => {} }, { 'X-As-Tenant' => 'isoa', Cookie => 'as-tenant=isoa' } );
        is encode_json($r), $plain, "$tool answers as B";
        unlike encode_json($r), qr/Only In A/, 'with nothing of A';
    }
};

# Every property name at every depth of a schema.
sub property_names ($schema) {
    return () unless ref $schema eq 'HASH';
    return map { ( $_, property_names( $schema->{properties}{$_} ), ) } sort keys %{ $schema->{properties} // {} },
        map { property_names( $schema->{$_} ) } qw( items additionalProperties ),
        map { ref $schema->{$_} eq 'ARRAY' ? map { property_names($_) } $schema->{$_}->@* : () } qw( anyOf oneOf allOf );
}

subtest 'no tool takes a tenant argument' => sub {
    for my $tool ( Registry::MCP->server->tools->@* ) {
        ok !( grep { /tenant|slug|schema|org|domain/i } property_names( $tool->input_schema // {} ) ), $tool->name;
    }
};

my %money = map { $_ => 1 } @Registry::MCP::Tools::MONEY;
# Tools whose answer holds no money for anyone: counts and names.
my %no_money_slice = map { $_ => 1 } qw( enrollment_trends waitlists upcoming_events );

# Every key at every depth, in the structured result and in the JSON the text content repeats.
sub money_in ($r) {
    my $res = $r->{result} // {};
    return money_keys($res), map { my $j = eval { decode_json( $_->{text} ) }; money_keys($j) } grep { $_->{type} eq 'text' } ( $res->{content} // [] )->@*;
}

subtest 'plain staff see no money field in any shared tool' => sub {
    for my $tool ( tool_names()->@* ) {
        my $staff = call_tool( $ha, $a_staff, $tool );
        my $fin   = call_tool( $ha, $a_fin, $tool );
        my $body  = encode_json($staff);
        is_deeply [ money_in($staff) ], [], "$tool: no money key for plain staff" or diag $body;
        # The seeded amounts: a 30000 price, a 2000 price, a 12345 payment, 20000 owed, and as a person would write them.
        unlike $body, qr/(?<![\w-])(?:30000|2000|12345|10000|20000|300\.00|20\.00|123\.45|100\.00|200\.00|\$300|\$20|\$123|\$100|\$200)(?![\w-])/, "$tool: no seeded amount for plain staff";
        if ( $money{$tool} ) {
            is $staff->{error}{code}, -32602, "$tool: not found for plain staff";
            ok scalar( () = money_in($fin) ), "$tool: money for the finance admin";
        }
        else {
            ok !$staff->{result}{isError} && !$staff->{error}, "$tool: answered plain staff";
            ok scalar( () = money_in($fin) ) || $no_money_slice{$tool}, "$tool: money for the finance admin, unless it carries none";
        }
    }
};

subtest 'plain staff get_program shows the offer but not its price' => sub {
    my $staff = call_tool( $ha, $a_staff, 'get_program' );
    ok !$staff->{result}{isError}, 'answered';
    like encode_json($staff), qr/Session offer \d+/, 'the offer is named, where the price would have been';
    like encode_json( call_tool( $ha, $a_fin, 'get_program' ) ), qr/"price_cents":30000/, 'the finance admin sees the price';
};

done_testing;
