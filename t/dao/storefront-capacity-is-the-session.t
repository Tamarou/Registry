#!/usr/bin/env perl
# ABOUTME: Places left on the storefront are the session resource's free units.
# ABOUTME: A day's own capacity is a room limit and answers a different question.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use experimental qw(defer);
use Test::More import => [qw(done_testing is ok subtest)];
defer { done_testing };

use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw(days_from_now);
use Test::Registry::Sessions qw(make_session session_offer);
use Registry::DAO;
use Registry::DAO::Entitlement;
use Registry::DAO::WorkflowSteps::ProgramListing;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
Test::Registry::Fixtures::create_tenant( $dao->db, { name => 'Cap Studio', slug => 'cap_studio' } );
$dao->db->query( 'SELECT clone_schema(?)', 'cap_studio' );
my $db = Registry::DAO->new( url => $test_db->uri, schema => 'cap_studio' )->db;

my $project = Test::Registry::Fixtures::create_project( $db, { name => 'Cap Programme' } );

# A session for twenty, meeting three times -- and ONE of those days is in a
# smaller room. The room limit is a fact about that day, not about how many
# children may join the session.
my $session = make_session( $db, name => 'Cap Session', project_id => $project->id, capacity => 20,
    days => [ map { days_from_now($_) } 7, 8, 9 ] );
$db->update( 'events', { capacity => 8 },
    { session_resource_id => $session->id, time => { '=' => $session->session_days($db)->[1]{time} } } );
my $version = session_offer( $db, $session, price_cents => 10000 );

sub listed () {
    my $listing = Registry::DAO::WorkflowSteps::ProgramListing->new(
        id => 1, slug => 'listing', workflow_id => 1,
        description => 'test', class => 'Registry::DAO::WorkflowSteps::ProgramListing',
    );
    my $data = $listing->prepare_template_data( $db, undef, {} );
    my ($prog) = grep { $_->{project}->name eq 'Cap Programme' } ( $data->{programs} // [] )->@*;
    return $prog ? ( grep { $_->{resource_id} eq $session->id } $prog->{sessions}->@* )[0] : undef;
}

subtest 'the storefront counts places against the session, not a room' => sub {
    my $listed = listed();
    ok $listed, 'the session is listed under its programme';

    # 20, not 8. The smaller room bounds who can be in the room that day; it
    # does not bound who may join the session.
    is $listed->{free}, 20, 'every place is still open';
};

subtest 'seats taken come off the session resource' => sub {
    Registry::DAO::Entitlement->grant( $db, {
        holder_user_id   => Test::Registry::Fixtures::create_user( $db, { username => 'cap_holder' } )->id,
        offer_version_id => $version->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', resource_id => $session->id, units => 3,
    } );
    is listed()->{free}, 17, 'three of twenty taken';
};
