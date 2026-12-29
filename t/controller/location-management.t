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
use Test::Registry::SoloVersion qw(accept_solo);
use Registry::DAO qw(Workflow);
use Registry::DAO::Location;
use Registry::DAO::Tenant;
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
      ->content_like(qr/Contact Person/, 'landed on contact form')
      ->element_exists_not('ul.errors', 'and no list of errors, for there are none');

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

subtest 'the page says who the contact is, and saving does not replace them' => sub {
    my $db     = $dao->db;
    my $person = sub ( $name, $type ) {
        my $user = Registry::DAO::User->create( $db, { username => lc $name, name => "$name Person", email => lc "$name\@contact.test", user_type => $type } );
        join_tenant( $dao, $user, $type );
        return $user;
    };
    # Aaron stands first in the list, whom a browser chooses when nobody is.
    my ( $aaron, $zoe, $mother ) = ( $person->( Aaron => 'staff' ), $person->( Zoe => 'staff' ), $person->( Mother => 'parent' ) );
    my $at_contact = sub ( $name, $contact ) {
        my $place = Registry::DAO::Location->create( $db, { name => $name, time_zone => 'America/New_York', contact_person_id => $contact && $contact->id } );
        open_details( action => 'edit', id => $place->id );
        my ( $action, $fields ) = form_of('location-details');
        $t->post_ok( $action => form => $fields )->status_is(200);
        return $place->id;
    };
    my $says   = sub { my $now = $t->tx->res->dom->at('#contact-now'); $now ? $now->all_text =~ s/\s+/ /gr =~ s/\A | \z//gr : undef };
    my $chosen = sub { [ $t->tx->res->dom->find('#contact-id option[selected]')->map( attr => 'value' )->each ] };
    my $has    = sub ($id) { Registry::DAO::Location->find( $db, { id => $id } )->contact_person_id };

    my $offered = $at_contact->( 'With Zoe', $zoe );
    is $says->(), 'The contact person is Zoe Person.', 'one of the list is named';
    is_deeply $chosen->(), [ $zoe->id ], 'and chosen';
    my ( $action, $fields ) = form_of('select-contact');
    $t->post_ok( $action => form => { %$fields, contact_mode => 'existing' } )->status_is(200)->content_like(qr/saved/i);
    is $has->($offered), $zoe->id, 'so that saving keeps them';

    my $parents = $at_contact->( 'With a mother', $mother );
    is $says->(), 'The contact person is Mother Person, who is not among those you can choose here. '
        . 'To save the location, choose somebody to take their place.', 'one who is not in the list is named, and why';
    is_deeply $chosen->(), [''], 'and nobody is chosen';
    ( $action, $fields ) = form_of('select-contact');
    $t->post_ok( $action => form => { %$fields, contact_mode => 'existing' } )->status_is(200);
    is $t->tx->res->dom->at('ul.errors li')->all_text, 'Choose the contact person from the list, or add a new one', 'so that saving as it is is refused';
    is $has->($parents), $mother->id, 'and replaces nobody';
    like $says->(), qr/Mother Person/, 'and the page still says it';
    choose_contact();
    is $has->($parents), $admin->id, 'one who is chosen is taken';

    $at_contact->( 'With nobody', undef );
    is $says->(), 'This location has no contact person yet.', 'a location without one says so';
    is_deeply $chosen->(), [''], 'and nobody is chosen';

    open_details( action => 'new' );
    ($action) = form_of('location-details');
    $t->post_ok( $action => form => { name => 'Quite new', time_zone => 'America/New_York' } )->status_is(200);
    is $says->(), undef, 'a new location says nothing';
    is_deeply $chosen->(), [''], 'and has nobody chosen';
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

my %ADDRESS = ( street_address => '1 Quay', unit => '4B', city => 'Tampa', state => 'FL', postal_code => '33601', country => 'US' );
my $places  = 0;
sub make_place (%has) {
    return Registry::DAO::Location->create($dao->db,
        { name => 'Place ' . ++$places, capacity => 12, time_zone => 'America/Chicago', address_info => {%ADDRESS}, %has });
}
sub place_now ($place) { Registry::DAO::Location->find($dao->db, { id => $place->id }) }

# Sends the details, which are accepted, and goes on to the end.
sub save_details ($action, $fields) {
    $t->post_ok($action => form => $fields)->status_is(200);
    choose_contact();
    $t->content_like(qr/saved/i, 'saved');
}

# What is said beside each field of the form shown now, by the field's name.
sub said_beside {
    my $dom = $t->tx->res->dom;
    return { map {
        my $field = $_;
        my @said  = map { $dom->at(qq{small.error[id="$_"]}) // () } split / /, $field->attr('aria-describedby') // '';
        is $_->parent->tag . '.' . $_->parent->attr('class'), 'div.form-group', 'the error stands in the group of its field' for @said;
        $field->attr('name') => join '|', map { $_->text } @said
    } $dom->find('[aria-invalid="true"]')->each };
}

# What a person sees chosen in the list of time zones: the first choice when none is marked.
sub zone_shown {
    my @options = $t->tx->res->dom->find('select[name=time_zone] option')->each;
    my ($chosen) = grep { exists $_->attr->{selected} } @options;
    return ( $chosen // $options[0] )->text;
}

# The form without what a browser sends beside the fields.
sub typed_in ($fields) { return { map { $_ => $fields->{$_} } grep { !/\A(?:_page_note|csrf_token)\z/ } keys %$fields } }

subtest 'editing keeps the country and unit' => sub {
    my $place = make_place();
    open_details(action => 'edit', id => $place->id);
    $t->text_is(h1 => 'Edit Location')->element_exists_not('main h2', 'the heading is there once');
    my ($action, $fields) = form_of('location-details');
    my %shown = %ADDRESS;
    delete @shown{qw( country unit )};
    is_deeply typed_in($fields), { %shown, name => $place->name, capacity => 12, time_zone => 'America/Chicago' },
        'the page shows what is stored, and neither the country nor the unit';
    save_details($action, { %$fields, state => 'GA', capacity => 30 });
    my $now = place_now($place);
    is_deeply [ $now->address_info, $now->capacity, $now->name, $now->time_zone ],
        [ { %ADDRESS, state => 'GA' }, 30, $place->name, 'America/Chicago' ], 'both are stored still, beside what was changed';

    open_details(action => 'edit', id => $place->id);
    ($action, $fields) = form_of('location-details');
    save_details($action, { %$fields, city => '', capacity => '' });
    $now = place_now($place);
    is_deeply [ $now->address_info, $now->capacity ],
        [ { map { $_ => { %ADDRESS, state => 'GA' }->{$_} } grep { $_ ne 'city' } keys %ADDRESS }, undef ], 'what is cleared goes, and only that';
};

subtest 'coordinates are kept' => sub {
    my %coordinates = ( coordinates => { lat => 27.9, lng => -82.4 } );
    for my $has_note (1, 0) {
        my $what  = $has_note ? 'with a note' : 'without a note';
        my $place = make_place(address_info => { %ADDRESS, %coordinates });
        for my $change ({ name => $place->name . ' again' }, { street_address => '2 Quay' }) {
            open_details(action => 'edit', id => $place->id);
            my ($action, $fields) = form_of('location-details');
            ok length $fields->{_page_note}, 'the form has a note';
            $t->content_unlike(qr/27\.9/, 'the form says nothing of them');
            delete $fields->{_page_note} if !$has_note;
            save_details($action, { %$fields, %$change });
            my $address = place_now($place)->address_info;
            is_deeply $address->{coordinates}, $change->{name} ? $coordinates{coordinates} : undef,
                $change->{name} ? "$what: kept while the place is the same" : "$what: dropped when the street changes";
            is $address->{street_address}, $change->{street_address} // '1 Quay', "$what: with the street as sent";
        }
    }
};

subtest 'a refused edit shows what was typed' => sub {
    my $place = make_place();
    open_details(action => 'edit', id => $place->id);
    my ($action, $fields) = form_of('location-details');
    my $name  = 'Kiln & <b>"Main"</b> {{tenant.name}}';
    my %typed = ( typed_in($fields)->%*, name => $name, city => 'St. Pete', capacity => '1e2' );
    for my $time (qw( first second )) {
        $t->post_ok($action => form => { %$fields, %typed })->status_is(200)->text_is(h1 => 'Edit Location');
        ($action, $fields) = form_of('location-details');
        is_deeply typed_in($fields), \%typed, "the $time time: every field holds what was typed";
        is $t->tx->res->dom->find('main b')->size, 0, 'and none of it is an element';
        is_deeply said_beside(), { capacity => 'Capacity must be a positive integer' }, 'the error is beside its field';
        is $t->tx->res->dom->find('.errors li')->map('text')->join('|'), 'Capacity must be a positive integer', 'and in the list';
    }
    $t->post_ok($action => form => { %$fields, name => ' ', time_zone => '' })->status_is(200);
    is_deeply said_beside(), {
        name      => 'Location name is required',
        capacity  => 'Capacity must be a positive integer',
        time_zone => 'Choose the time zone this location is in',
    }, 'each error is beside its own field';
    is zone_shown(), 'Choose one', 'a time zone that was taken away is not put back';
    is_deeply place_now($place)->address_info, \%ADDRESS, 'nothing is stored';

    save_details($action, { %$fields, name => $name, capacity => 40 });
    my $now = place_now($place);
    is_deeply [ $now->name, $now->capacity, $now->address_info ], [ $name, 40, { %ADDRESS, city => 'St. Pete' } ], 'put right, it is stored as typed';
};

subtest 'a new location starts empty' => sub {
    make_place();
    open_details(action => 'new');
    $t->text_is(h1 => 'New Location')->element_exists_not('main h2', 'the heading is there once')
      ->element_exists('select[name=time_zone][required]', 'a time zone is required')
      ->element_exists('input[name=name][required]', 'and a name')
      ->element_exists_not('[aria-invalid], .errors', 'nothing is wrong yet');
    is zone_shown(), 'Choose one', 'no time zone is chosen';
    is $t->tx->res->dom->at('select[name=time_zone] option')->val, '', 'which sends none, so a browser asks for one';
    my (undef, $fields) = form_of('location-details');
    is_deeply typed_in($fields), { map { $_ => '' } qw( name time_zone street_address city state postal_code capacity ) }, 'no answer is filled in';
    is $t->tx->res->dom->find('label.required')->map('text')->join('|'), 'Name|Time zone', 'the two that are required are marked';
};

subtest 'a form from before the deploy' => sub {
    my $place = make_place(address_info => { %ADDRESS, coordinates => { lat => 1, lng => 2 } });
    my %sent  = ( name => 'Old Form', time_zone => 'America/New_York', street_address => '1 Quay', city => 'Tampa', state => 'FL', postal_code => '33601', capacity => '25' );
    open_details(action => 'edit', id => $place->id);
    my ($action) = form_of('location-details');

    $t->post_ok($action => form => { %sent, city => 'Ocala', capacity => '1e2' })->status_is(200);
    (undef, my $fields) = form_of('location-details');
    is_deeply typed_in($fields), { %sent, city => 'Ocala', capacity => '1e2' }, 'refused, it comes back with everything typed';
    is_deeply said_beside(), { capacity => 'Capacity must be a positive integer' }, 'and what is wrong';

    save_details($action, {%sent});
    my $now = place_now($place);
    is_deeply [ $now->name, $now->time_zone, $now->capacity ], [ 'Old Form', 'America/New_York', 25 ], 'accepted, it is stored';
    is_deeply { $now->address_info->%{qw( street_address city state postal_code )} }, { %sent{qw( street_address city state postal_code )} }, 'with the address it had';
    is_deeply $now->address_info->{coordinates}, { lat => 1, lng => 2 }, 'and its coordinates, as the place is the same';

    open_details(action => 'new');
    ($action) = form_of('location-details');
    save_details($action, { %sent, name => 'Old New Form', postal_code => '' });
    $now = $stored->('Old New Form');
    is_deeply [ $now->address_info, $now->capacity, $now->time_zone ],
        [ { street_address => '1 Quay', city => 'Tampa', state => 'FL' }, 25, 'America/New_York' ], 'and so is a new location';
};

subtest 'a time zone that is missing or no longer offered' => sub {
    open_details(action => 'new');
    my ($action, $fields) = form_of('location-details');
    is zone_shown(), 'Choose one', 'a new location has none, and never the first of the list';
    $t->post_ok($action => form => { %$fields, name => 'No Zone' })->status_is(200);
    is_deeply said_beside(), { time_zone => 'Choose the time zone this location is in' }, 'sent like that, it is refused';
    is zone_shown(), 'Choose one', 'and still none is chosen';
    is $stored->('No Zone'), undef, 'nothing is stored';

    my $place = make_place();
    $dao->db->query('ALTER TABLE locations DISABLE TRIGGER locations_time_zone_known');
    $dao->db->update('locations', { time_zone => 'Mars/Olympus' }, { id => $place->id });
    $dao->db->query('ALTER TABLE locations ENABLE TRIGGER locations_time_zone_known');
    is place_now($place)->time_zone, 'Mars/Olympus', 'a zone that is no longer offered is stored';

    open_details(action => 'edit', id => $place->id);
    for my $time (qw( first second )) {
        ($action, $fields) = form_of('location-details');
        is zone_shown(), 'Mars/Olympus (current)', 'the form shows it, marked';
        is $fields->{time_zone}, 'Mars/Olympus', 'and sends it';
        $t->post_ok($action => form => $fields)->status_is(200);
        is_deeply said_beside(), { time_zone => 'Choose the time zone this location is in' }, "it is refused the $time time, beside the field";
        is place_now($place)->time_zone, 'Mars/Olympus', 'the stored zone is unchanged';
    }
    ($action, $fields) = form_of('location-details');
    save_details($action, { %$fields, time_zone => 'America/Denver' });
    is place_now($place)->time_zone, 'America/Denver', 'another one can be chosen';
};

subtest 'who may open the location form' => sub {
    my %tenant = map {
        $_ => Registry::DAO::Tenant->provision($dao->db, { name => $_, slug => $_, users => [] })
    } qw( clayhouse elsewhere );
    accept_solo($dao, $_) for values %tenant;    # which lets them run the workflow

    # The admin of the other tenant is known at the first one too, with no role there.
    my %user;
    for my $role (qw( parent student staff admin outsider )) {
        $user{$role} = Registry::DAO::User->create($dao->db,
            { username => "at_$role", name => "\u$role Person", email => "$role\@who.test", user_type => 'parent' });
        my $home = $role eq 'outsider' ? 'elsewhere' : 'clayhouse';
        $tenant{$home}->add_user($dao->db, $user{$role}, 0, $role eq 'outsider' ? 'admin' : $role);
        $dao->db->query('SELECT copy_user(dest_schema => ?, user_id => ?)', $_, $user{$role}->id)
            for $role eq 'outsider' ? qw( clayhouse elsewhere ) : 'clayhouse';
    }
    my $tenant_db = $dao->connect_schema('clayhouse')->db;
    my $place = Registry::DAO::Location->create($tenant_db, { name => 'SECRET HALL', time_zone => 'America/Chicago',
        address_info => { street_address => '77 SECRET STREET', city => 'SECRETVILLE' } });

    # An application of its own: everyone at the one above is its admin.
    my $web = Test::Registry::Mojo->new('Registry');
    {
        my $routes = $web->app->routes;
        my $before = $routes->children->@*;
        $routes->get('/sign-in-probe/:id')->to( cb => sub ($c) {
            $c->session( user_id => $c->stash('id') );
            $c->render( text => 'signed in' );
        } );
        unshift $routes->children->@*, splice $routes->children->@*, $before;
    }

    # Each request goes to this host, also one that follows a redirect.
    my $host;
    $web->ua->on(start => sub ($, $tx) { $tx->req->headers->host("$host.localhost") });
    my $sign_in = sub ($who, $where) {
        $host = $where;
        $web->reset_session;
        $web->get_ok('/sign-in-probe/' . $user{$who}->id)->status_is(200) if $user{$who};
    };
    my $start = '/location-management';
    my %open  = ( action => 'edit', id => $place->id );
    my %wrong = ( name => 'TYPED NAME', city => 'TYPED CITY', time_zone => 'America/Chicago', capacity => '1e2' );

    my $address;
    for my $who (qw( admin staff )) {
        $sign_in->($who, 'clayhouse');
        $web->ua->max_redirects(5);
        $web->post_ok($start => form => {%open})->status_is(200)->content_like(qr/77 SECRET STREET/, "$who: gets the form");
        $address = $web->tx->res->dom->at('form[action*="/location-details"]')->attr('action');
        $web->get_ok($address)->status_is(200)->content_like(qr/77 SECRET STREET/, "$who: and again by its address");
        $web->post_ok($address => form => {%wrong})->status_is(200)->content_like(qr/TYPED CITY/, "$who: and the refused form");
    }

    for my $who (qw( visitor parent student outsider )) {
        for my $where ('clayhouse', $who eq 'outsider' ? 'elsewhere' : ()) {
            $sign_in->($who, $where);
            for my $htmx ({}, { 'HX-Request' => 'true' }) {
                for my $ask ([ get_ok => $start ], [ get_ok => $address ], [ post_ok => $start, \%open ], [ post_ok => $address, {} ], [ post_ok => $address, \%wrong ]) {
                    my ($method, $path, $form) = @$ask;

                    # The admin of the other tenant may start its own run at home.
                    next if $where eq 'elsewhere' && $path eq $start && !$form;
                    for my $follow (0, 5) {
                        $web->ua->max_redirects($follow);
                        $web->$method($path => $htmx => $form ? ( form => {%$form} ) : ());
                        $web->status_is($who eq 'visitor' ? 302 : 403) if !$follow && $where eq 'clayhouse';
                        $web->content_unlike(qr/SECRET|TYPED|location-details|_page_note|data-refusal="session"/, "$who at $where: no location and no form");
                    }
                }
            }
        }
    }
    is_deeply [ map { $_->name } Registry::DAO::Location->list($tenant_db)->@* ], ['SECRET HALL'], 'nothing was changed';
};

done_testing();
