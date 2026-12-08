# ABOUTME: Tests that the storefront's advertised price is one anyone can be charged.
# ABOUTME: A conditional or closed price never sets the floor; the cart's preselected choice agrees.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw(days_from_now);
use Test::Registry::Sessions qw(make_session session_offer);
use Test::Registry::Offers qw(offer_terms);
use Registry::DAO::Offer;
use Registry::DAO::OfferVersion;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowStep;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

my $workflow = Registry::DAO::Workflow->create($db, {
    name => 'Advertised Storefront', slug => 'advertised-storefront',
    description => 'Lists programmes',
});
Registry::DAO::WorkflowStep->create($db, {
    workflow_id => $workflow->id, slug => 'program-listing',
    class => 'Registry::DAO::WorkflowSteps::ProgramListing',
    description => 'Browse Available Programs',
});
$workflow->update($db, { first_step => 'program-listing' }, { id => $workflow->id });
$workflow = Registry::DAO::Workflow->find($db, { id => $workflow->id });

my $step = $workflow->first_step($db);
my $run  = $workflow->new_run($db);

my $session = make_session($db, name => 'Advertised Week', capacity => 20,
    days => [ map { days_from_now($_) } 30 .. 32 ]);

# What the storefront says of $session now.
sub listed () {
    my $data = $step->prepare_template_data($db, $run, {});
    my ($listed) = grep { $_->{resource_id} eq $session->id }
        map { $_->{sessions}->@* } $data->{programs}->@*;
    return $listed;
}

# What the cart preselects for a child with no sibling: the cheapest version
# whose conditions are met.
sub cart_price () {
    my $at = DateTime->now->iso8601 . 'Z';
    my ($first) = grep { !$_->{unmet}->@* }
        Registry::DAO::OfferVersion->choosable_for($db, $session->id, { at => $at })->@*;
    return $first->{version}->price_cents;
}

my $standard = session_offer($db, $session, price_cents => 30000);
# Cheaper, but nobody can be charged $200 any more.
session_offer($db, $session, price_cents => 20000,
    conditions => [ { kind => 'before', at => '2020-01-01T00:00:00Z' } ]);

subtest 'a closed early bird does not set the advertised price' => sub {
    my $listed = listed();
    ok $listed, 'the session is listed';
    is $listed->{from_cents}, 30000, 'the price is the one anyone can get';
    is $listed->{from_price}, '$300', 'and reads as money';
    is $listed->{from_cents}, cart_price(), 'it equals what the cart preselects for one child';
    ok !$listed->{conditions_words}, 'and no conditional price is announced';
};

subtest 'an open early bird and a sibling rate are announced, never advertised' => sub {
    session_offer($db, $session, price_cents => 25000,
        conditions => [ { kind => 'before', at => '2099-01-01T00:00:00Z' } ]);
    session_offer($db, $session, price_cents => 27500,
        conditions => [ { kind => 'family_holds_entitlement' } ]);

    my $listed = listed();
    is $listed->{from_cents}, 30000, 'the floor is still the unconditioned price';
    is $listed->{conditions_words}, 'Sibling and early-bird prices available', 'the others are announced';
};

subtest 'a retired version is not advertised' => sub {
    # Offers are append-only versions: publishing the next one retires the last.
    my $offer = Registry::DAO::Offer->find($db, { id => $standard->offer_id });
    $offer->draft($db, offer_terms($session->id, price_cents => 42000))->publish($db);

    is listed()->{from_cents}, 42000, 'the revised price is advertised, not the retired 30000';
};

subtest 'a session whose every version has a condition has no from price' => sub {
    my $only = make_session($db, name => 'Only Sibling', days => [ map { days_from_now($_) } 40 .. 41 ]);
    session_offer($db, $only, price_cents => 27500, conditions => [ { kind => 'family_holds_entitlement' } ]);

    my $data = $step->prepare_template_data($db, $run, {});
    my ($listed) = grep { $_->{resource_id} eq $only->id } map { $_->{sessions}->@* } $data->{programs}->@*;
    ok $listed, 'it is still listed: a version buys it';
    ok !defined $listed->{from_cents}, 'with no price anyone can get';
    is $listed->{conditions_words}, 'Sibling prices available', 'and the condition announced';
};

done_testing;
