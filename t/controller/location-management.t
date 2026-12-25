#!/usr/bin/env perl
# ABOUTME: Controller tests for location-management workflow end-to-end.
# ABOUTME: Exercises list + new + details + contact flow over HTTP.
use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Registry;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw(authenticate_as);
use Test::Registry::Helpers qw(join_tenant);
use Registry::DAO qw(Workflow);
use Registry::DAO::Location;
use Registry::DAO::User;
use Mojo::Home;
use YAML::XS qw(Load);

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;

# Load workflows including the one we just added.
my @files = Mojo::Home->new->child('workflows')->list_tree->grep(qr/\.ya?ml$/)->each;
for my $file (@files) {
    next if Load($file->slurp)->{draft};
    Workflow->from_yaml($dao, $file->slurp);
}

my $t = Test::Registry::Mojo->new('Registry');
$t->ua->max_redirects(5);

my $admin = $dao->create(User => {
    username  => 'loc_admin',
    name      => 'Admin',
    email     => 'loc@test.local',
    user_type => 'admin',
});
join_tenant( $dao, $admin );
authenticate_as($t, $admin);

subtest 'list view shows empty state and Create button' => sub {
    $t->get_ok('/location-management')
      ->status_is(200)
      ->content_like(qr/Locations/,              'page heading')
      ->content_like(qr/Create New Location/,    'create button present');
};

subtest 'full create flow with inline new-user contact' => sub {
    # Step 1: click Create New
    my $body = $t->get_ok('/location-management')->tx->res->body;
    my ($action) = $body =~ m{action="([^"]*list-or-create[^"]*)"};
    ok($action, 'found list-or-create action');

    $t->post_ok($action => form => { action => 'new' })
      ->status_is(200)
      ->content_like(qr/New Location/, 'landed on details form')
      ->element_exists('select[name="time_zone"][required] option[value="America/New_York"]',
          'details form asks for the time zone from the real zone list');

    # Step 2: submit details
    $body = $t->tx->res->body;
    ($action) = $body =~ m{action="([^"]*location-details[^"]*)"};
    ok($action, 'found details action');

    $t->post_ok($action => form => {
        name           => 'Riverside School',
        street_address => '100 River Rd',
        city           => 'Orlando',
        state          => 'FL',
        postal_code    => '32819',
        capacity       => 20,
        time_zone      => 'America/New_York',
    })->status_is(200)
      ->content_like(qr/Contact Person/, 'landed on contact form');

    # Step 3: create a new contact user inline
    $body = $t->tx->res->body;
    ($action) = $body =~ m{action="([^"]*select-contact[^"]*)"};
    ok($action, 'found contact action');

    $t->post_ok($action => form => {
        contact_mode  => 'new',
        contact_name  => 'Pat the Principal',
        contact_email => 'pat@riverside.local',
    })->status_is(200)
      ->content_like(qr/saved/i, 'complete page reached');

    # Verify DB state.
    my $loc = Registry::DAO::Location->find($dao->db, { name => 'Riverside School' });
    ok($loc, 'location created');
    is($loc->capacity, 20, 'capacity stored');
    is($loc->time_zone, 'America/New_York', 'time zone stored');
    ok($loc->contact_person_id, 'contact_person_id set');

    my $user = Registry::DAO::User->find($dao->db, { id => $loc->contact_person_id });
    is($user->email, 'pat@riverside.local', 'contact user was created inline');
};

# The form of $step on the page shown now: where it is sent to, and what it holds.
sub form_of ($step) {
    my $form = $t->tx->res->dom->at(qq{form[action*="/$step"]});
    ok $form, "the page shows the form of $step" or return ( '', {} );
    return $form->attr('action'),
        { map { $_->attr('name') => $_->val // '' } $form->find('input[name]:not([type=radio]), select[name]')->each };
}

# A new run, standing on the details form: of a new location, or of the one with $id.
sub open_details (%choice) {
    $t->reset_session;
    $t->get_ok('/location-management');
    my ($action) = form_of('list-or-create');
    $t->post_ok($action => form => {%choice})->status_is(200);
}

sub choose_contact {
    my ($action) = form_of('select-contact');
    $t->post_ok($action => form => { contact_mode => 'existing', contact_id => $admin->id })->status_is(200);
}

my $stored = sub ($name) { Registry::DAO::Location->find($dao->db, { name => $name }) };

subtest 'a name taken before the contact is chosen' => sub {
    my %answer = ( name => 'Boat House', city => 'Tampa', capacity => '12', time_zone => 'America/Chicago' );
    my $edited = Registry::DAO::Location->create($dao->db,
        { name => 'Pier', time_zone => 'America/New_York', address_info => { city => 'Orlando' } });

    for my $choice ({ action => 'new' }, { action => 'edit', id => $edited->id }) {
        my $what = $choice->{action};
        open_details(%$choice);
        my ($action) = form_of('location-details');
        $t->post_ok($action => form => {%answer})->status_is(200)->content_like(qr/Contact Person/);
        my $other = Registry::DAO::Location->create($dao->db, { name => 'Boat House', time_zone => 'America/New_York' });

        choose_contact();
        $t->text_is('h2', 'Contact Person for Boat House', "$what: still on the contact page");
        is $t->tx->res->dom->at('ul.errors li')->all_text,
            "Another location now has this name, so nothing was saved. "
            . "Go back to the location's details and give this one another name.", "$what: the refusal";
        my $link = $t->tx->res->dom->at('ul.errors li a');
        is $link->text, "the location's details", "$what: with a link";

        # The start page shows the same run, so its link has to work too.
        $t->get_ok('/location-management')->text_is('h2', 'Contact Person for Boat House');

        $t->get_ok($link->attr('href'))->status_is(200);
        ($action, my $fields) = form_of('location-details');
        is_deeply { %$fields{ keys %answer } }, \%answer, "$what: the details hold what was typed";
        $t->post_ok($action => form => { %$fields, name => 'Boat House' })->status_is(200)
          ->text_is('ul.errors li', 'Another location has this name. Give this one its own.', "$what: the same name is refused there");
        ($action, $fields) = form_of('location-details');
        $t->post_ok($action => form => { %$fields, name => "Boat House $what" })->status_is(200)
          ->text_is('h2', "Contact Person for Boat House $what", "$what: renamed");
        choose_contact();
        $t->content_like(qr/saved/i, "$what: saved");

        my $saved = $stored->("Boat House $what");
        is_deeply [ $saved->address_info, $saved->capacity, $saved->time_zone ],
            [ { city => 'Tampa' }, 12, 'America/Chicago' ], "$what: with everything else that was typed";
        $dao->db->delete('locations', { id => $other->id });
    }
    is $stored->('Pier'), undef, 'the edited location was renamed, not copied';
};

subtest 'going back to change the city' => sub {
    open_details(action => 'new');
    my ($action) = form_of('location-details');
    my %answer = ( name => 'Harbor', city => 'Orlando', time_zone => 'America/New_York' );
    $t->post_ok($action => form => {%answer})->status_is(200);

    $t->get_ok($action)->status_is(200);
    ($action, my $fields) = form_of('location-details');
    $t->post_ok($action => form => { %$fields, city => 'Tampa' })->status_is(200)
      ->text_is('h2', 'Contact Person for Harbor');
    choose_contact();
    is_deeply $stored->('Harbor')->address_info, { city => 'Tampa' }, 'the new city is saved';
};

done_testing();
