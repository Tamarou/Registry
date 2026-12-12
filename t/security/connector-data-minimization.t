#!/usr/bin/env perl
# ABOUTME: Proves no connector tool returns a family member's personal data, for a finance admin and for plain staff.
# ABOUTME: A child, parent, emergency contact and medical note sit behind the tools; the tests loop over every tool the server offers.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Connector qw( connector_tenant connected_client call_with_valid_args tool_names family_seed );
use Mojo::JSON qw( encode_json );
use Registry;
use Registry::MCP;
use Registry::MCP::Tools;

local $ENV{REGISTRY_BASE_DOMAINS}        = 'localhost';
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;
my $p    = connector_tenant( $dao, 'minp' );
my $seed = family_seed( $dao->connect_schema('minp')->db );
my $h    = 'minp.localhost';
my $m    = Test::Registry::Mojo->new('Registry');
$m->ua->max_redirects(0);
sub connect_as ($user) { connected_client( Test::Registry::Mojo->new('Registry'), $h, $user )->{access_token} }
my %token = ( 'a finance admin' => connect_as( $p->{finance_staff} ), 'plain staff' => connect_as( $p->{staff} ) );

# What each tool must show of the seeded family's slice, so the check below runs on a body that saw their records.
my %sees = (
    tenant_overview         => [ qr/"active_enrollments":2/, qr/"waitlist_entries":1/, qr/"todays_events":1/ ],
    revenue_summary         => [qr/"cents":12345/],
    # The two instalments fall due 25 days apart, in one month or two, so match one of them rather than their sum.
    outstanding_instalments => [ qr/"cents":10000/, qr/"past_due_count":1/ ],
    booked_revenue          => [ qr/Only In A/, qr/"cents":20000/ ],
    capacity_and_pricing    => [ qr/Only In A Full/, qr/"price_cents":2000/ ],
    list_programs           => [ qr/Only In A/, qr/"active_enrollments":1/ ],
    get_program             => [ qr/Only In A/, qr/"price_cents":30000/ ],
    enrollment_trends       => [qr/"data":\[2\]/],
    waitlists               => [ qr/Only In A Full/, qr/"waiting":1/ ],
    upcoming_events         => [ qr/Only In A/, qr/"filled":1/ ],
);
my %money = map { $_ => 1 } @Registry::MCP::Tools::MONEY;

for my $tool ( tool_names()->@* ) {
    subtest "$tool returns no family member's personal data" => sub {
        for my $who ( sort keys %token ) {
            my $r    = call_with_valid_args( $m, $h, $token{$who}, $tool, program_id => $seed->{program_id} );
            my $body = encode_json($r);
            if ( $r->{error} ) {
                ok $who eq 'plain staff' && $money{$tool} && $r->{error}{code} == -32602 && $r->{error}{message} =~ /not found/,
                    "$who: a money tool is not found for them" or diag $body;
            }
            else {
                ok $r->{result} && !$r->{result}{isError}, "$who: answered" or diag $body;
            }
            if ( $who eq 'a finance admin' ) {
                my @want = ( $sees{$tool} // [] )->@*;
                ok scalar @want, "$tool: says what of the seed it must show" or next;
                like $body, $_, "$who: the body saw the family's records ($_)" for @want;
            }
            unlike $body, qr/\Q$_\E/i, "$who: no $_" for 'Zephyrine', 'Quillfeather', '2018-03-14', 'quill.parent@example.test', 'Quill Parent', 'Ottoline', '555-0142', $seed->{medical_note};
        }
    };
}

done_testing;
