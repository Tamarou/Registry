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

subtest 'the seeded family sits behind the tools' => sub {
    for my $tool (qw( list_programs get_program waitlists booked_revenue upcoming_events capacity_and_pricing )) {
        like encode_json( call_with_valid_args( $m, $h, $token{'a finance admin'}, $tool, program_id => $seed->{program_id} ) ), qr/Only In A/, "$tool shows the program their child is in";
    }
};

for my $tool ( tool_names()->@* ) {
    subtest "$tool returns no family member's personal data" => sub {
        for my $who ( sort keys %token ) {
            my $r    = call_with_valid_args( $m, $h, $token{$who}, $tool, program_id => $seed->{program_id} );
            my $body = encode_json($r);
            ok $r->{result} || $who eq 'plain staff' && $r->{error}, "$who: answered or, for a money tool, refused" or diag $body;
            unlike $body, qr/\Q$_\E/i, "$who: no $_" for 'Zephyrine', 'Quillfeather', '2018-03-14', 'quill.parent@example.test', 'Quill Parent', 'Ottoline', '555-0142', $seed->{medical_note};
        }
    };
}

done_testing;
