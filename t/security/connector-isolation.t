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
use Registry::DAO::TenantDomain;

local $ENV{REGISTRY_BASE_DOMAINS}        = 'localhost';
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;
my $a    = connector_tenant( $dao, 'isoa' );
my $b    = connector_tenant( $dao, 'isob' );
my $seed = family_seed( $dao->connect_schema('isoa')->db );
my ( $ha, $hb ) = ( 'isoa.localhost', 'isob.localhost' );
my $m = Test::Registry::Mojo->new('Registry');
$m->ua->max_redirects(0);
sub connect_as ( $user, $host ) { connected_client( Test::Registry::Mojo->new('Registry'), $host, $user )->{access_token} }
my ( $a_fin, $b_fin, $a_staff, $b_staff ) = ( connect_as( $a->{finance_staff}, $ha ), connect_as( $b->{finance_staff}, $hb ), connect_as( $a->{staff}, $ha ), connect_as( $b->{staff}, $hb ) );
sub call_tool ( $host, $token, $tool ) { call_with_valid_args( $m, $host, $token, $tool, program_id => $seed->{program_id} ) }

for my $tool ( tool_names()->@* ) {
    subtest "$tool at tenant B never shows tenant A's data" => sub {
        my $at_a = encode_json( call_tool( $ha, $a_fin, $tool ) );
        my $at_b = encode_json( call_tool( $hb, $b_fin, $tool ) );
        isnt $at_b, $at_a, 'what A holds is not what B answers';
        unlike $at_b, qr/Only In A/i, 'no program of A';
        unlike $at_b, qr/\Q$seed->{program_id}\E/, 'nor its id';
    };
}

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
    mcp( $m, $hb, $b_fin, 'tools/call', { name => 'list_programs', arguments => {} } );
    is $m->tx->res->code, 200, 'while B\'s own token works at B';
};

subtest 'X-As-Tenant naming A, with B\'s token at B, still reads B' => sub {
    for my $tool (qw( tenant_overview list_programs waitlists )) {
        my $plain = encode_json( mcp( $m, $hb, $b_fin, 'tools/call', { name => $tool, arguments => {} } ) );
        my $r = mcp( $m, $hb, $b_fin, 'tools/call', { name => $tool, arguments => {} }, { 'X-As-Tenant' => 'isoa', Cookie => 'as-tenant=isoa' } );
        is encode_json($r), $plain, "$tool answers as B";
        unlike encode_json($r), qr/Only In A/, 'with nothing of A';
    }
};

subtest 'no tool takes a tenant argument' => sub {
    for my $tool ( Registry::MCP->server->tools->@* ) {
        my $props = $tool->input_schema->{properties} // {};
        ok !( grep { /tenant|slug|schema/i } keys %$props ), $tool->name;
    }
};

# Every key at every depth, in the structured result and in the JSON the text content repeats.
sub money_in ($r) {
    my $res = $r->{result} // {};
    return money_keys($res), map { my $j = eval { decode_json( $_->{text} ) }; money_keys($j) } grep { $_->{type} eq 'text' } ( $res->{content} // [] )->@*;
}

subtest 'plain staff see no money field in any shared tool' => sub {
    my $seen_by_finance = 0;
    for my $tool ( tool_names()->@* ) {
        my $staff = call_tool( $ha, $a_staff, $tool );
        is_deeply [ money_in($staff) ], [], "$tool: none for plain staff" or diag encode_json($staff);
        $seen_by_finance += () = money_in( call_tool( $ha, $a_fin, $tool ) );
    }
    ok $seen_by_finance > 10, 'while the same tools do carry money for finances' or diag $seen_by_finance;
};

done_testing;
