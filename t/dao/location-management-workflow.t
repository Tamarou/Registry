#!/usr/bin/env perl
# ABOUTME: DAO-level tests for the location-management workflow steps.
# ABOUTME: Covers list/create/edit with contact-person selection or inline create.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use experimental 'keyword_any';
use Test::Registry::DB;
use Test::Registry::Helpers qw( join_tenant own_run_right );
use Test::Registry::Fixtures;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowStep;
use Registry::DAO::Location;
use Registry::DAO::User;

my $tdb = Test::Registry::DB->new;
my $dao = $tdb->db;

my $tenant = Test::Registry::Fixtures::create_tenant($dao->db, {
    name => 'Location Mgmt Tenant',
    slug => 'loc_mgmt',
});
$dao->db->query('SELECT clone_schema(?)', 'loc_mgmt');
$dao = Registry::DAO->new(url => $tdb->uri, schema => 'loc_mgmt');
my $db = $dao->db;

# Seed a user and a location to exercise edit and dropdown paths.
my $existing_user = Registry::DAO::User->create($db, {
    name      => 'Existing Contact',
    username  => 'existing_contact',
    email     => 'contact@test.local',
    user_type => 'staff',
});

my $seeded_location = Registry::DAO::Location->create($db, { time_zone => 'America/New_York',
    name              => 'Dr Phillips Elementary',
    address_info      => { city => 'Orlando' },
    capacity          => 25,
    contact_person_id => $existing_user->id,
});

# Build the workflow matching the YAML we'll ship.
my $workflow = Registry::DAO::Workflow->create($db, {
    name        => 'Location Management',
    slug        => 'location-management',
    description => 'Manage locations',
    first_step  => 'list-or-create',
});
own_run_right( $db, $workflow );
$workflow->add_step($db, {
    slug        => 'list-or-create',
    description => 'List existing locations or start a new one',
    class       => 'Registry::DAO::WorkflowSteps::LocationList',
});
$workflow->add_step($db, {
    slug        => 'location-details',
    description => 'Name, address, capacity',
    class       => 'Registry::DAO::WorkflowSteps::LocationDetails',
});
$workflow->add_step($db, {
    slug        => 'select-contact',
    description => 'Pick the contact person for this location',
    class       => 'Registry::DAO::WorkflowSteps::LocationContact',
});
$workflow->add_step($db, {
    slug        => 'complete',
    description => 'Done',
    class       => 'Registry::DAO::WorkflowStep',
});

subtest 'list step shows existing locations' => sub {
    require_ok 'Registry::DAO::WorkflowSteps::LocationList';

    my $step = Registry::DAO::WorkflowStep->find($db, {
        workflow_id => $workflow->id, slug => 'list-or-create',
    });
    my $run = $workflow->new_run($db);

    my $data = $step->prepare_template_data($db, $run);
    ok($data->{locations}, 'locations returned');
    is(scalar @{$data->{locations}}, 1, 'one seeded location');
    is($data->{locations}[0]->name, 'Dr Phillips Elementary', 'correct name');
};

subtest 'list step Create New advances to details with no editing id' => sub {
    my $step = Registry::DAO::WorkflowStep->find($db, {
        workflow_id => $workflow->id, slug => 'list-or-create',
    });
    my $run = $workflow->new_run($db);

    my $result = $step->process($db, { action => 'new' }, $run);
    is($result->{next_step}, 'location-details', 'advances to details');
};

subtest 'list step Edit picks an existing location by id' => sub {
    my $step = Registry::DAO::WorkflowStep->find($db, {
        workflow_id => $workflow->id, slug => 'list-or-create',
    });
    my $run = $workflow->new_run($db);

    my $result = $step->process($db, {
        action => 'edit', id => $seeded_location->id,
    }, $run);
    is($result->{next_step}, 'location-details', 'advances to details');
    is($run->data->{editing_location_id}, $seeded_location->id,
       'editing_location_id stored in run data');
};

subtest 'list step rejects edit of unknown id' => sub {
    my $step = Registry::DAO::WorkflowStep->find($db, {
        workflow_id => $workflow->id, slug => 'list-or-create',
    });
    my $run = $workflow->new_run($db);

    my $result = $step->process($db, {
        action => 'edit', id => '00000000-0000-0000-0000-000000000000',
    }, $run);
    ok($result->{stay}, 'stays on step for unknown id');
    ok($result->{errors}, 'returns errors');
};

subtest 'details step validates required fields' => sub {
    require_ok 'Registry::DAO::WorkflowSteps::LocationDetails';

    my $step = Registry::DAO::WorkflowStep->find($db, {
        workflow_id => $workflow->id, slug => 'location-details',
    });
    my $run = $workflow->new_run($db);

    my $result = $step->process($db, { name => '' }, $run);
    ok($result->{errors}, 'returns errors when name missing');
    ok((any { /name/i } @{$result->{errors}}), 'error mentions name');
};

subtest 'details step stores form data in run data for next step' => sub {
    my $step = Registry::DAO::WorkflowStep->find($db, {
        workflow_id => $workflow->id, slug => 'location-details',
    });
    my $run = $workflow->new_run($db);

    my $result = $step->process($db, {
        name           => 'New Studio',
        street_address => '123 Art Way',
        city           => 'Orlando',
        state          => 'FL',
        postal_code    => '32819',
        capacity       => 15,
        time_zone      => 'America/Chicago',
    }, $run);

    ok(!$result->{errors}, 'no errors') or diag(explain($result));
    is($result->{next_step}, 'select-contact', 'advances to contact step');

    my $pending = $run->data->{location_pending};
    ok($pending, 'pending location payload stored');
    is($pending->{name}, 'New Studio', 'name carried forward');
    is($pending->{address_info}{city}, 'Orlando', 'address_info carried');
    is($pending->{capacity}, 15, 'capacity carried');
    is($pending->{time_zone}, 'America/Chicago', 'time zone carried');
};

subtest 'details step refuses a missing or unknown time zone' => sub {
    my $step = Registry::DAO::WorkflowStep->find($db, {
        workflow_id => $workflow->id, slug => 'location-details',
    });
    for my $zone (undef, '', 'Mars/Olympus', '+05:00', 'america/new_york') {
        my $run    = $workflow->new_run($db);
        my $result = $step->process($db, { name => 'Zoneless', time_zone => $zone }, $run);
        ok((any { /time zone/i } @{ $result->{errors} // [] }),
           'refused: ' . ($zone // 'undef'));
        ok(!$run->data->{location_pending}, '... and nothing pending');
    }
};

subtest 'details step pre-populates form when editing' => sub {
    my $step = Registry::DAO::WorkflowStep->find($db, {
        workflow_id => $workflow->id, slug => 'location-details',
    });
    my $run = $workflow->new_run($db);
    $run->update_data($db, { editing_location_id => $seeded_location->id });

    my $data = $step->prepare_template_data($db, $run);
    is($data->{name}, 'Dr Phillips Elementary', 'name pre-filled');
    is($data->{city}, 'Orlando', 'city pre-filled');
    is($data->{capacity}, 25, 'capacity pre-filled');
    ok($data->{editing}, 'editing flag set');
    is($data->{time_zone}, 'America/New_York', 'time zone pre-filled');
    ok((grep { $_ eq 'America/New_York' } @{ $data->{time_zones} }), 'zone list offered');
};

# The role that somebody has in the tenant counts, as everywhere, and not the user_type of their account.
subtest 'the contact step offers the staff and admins of the tenant, and takes those' => sub {
    my $platform = $tdb->db;
    my $step     = $workflow->get_step( $db, { slug => 'select-contact' } );
    my $n        = 0;
    my $person   = sub ( $type, $role, $is_here = 1 ) {
        $n++;
        my $user = Registry::DAO::User->create( $platform->db, { username => "contact_$n", name => "Contact $n", email => "contact_$n\@role.test", user_type => $type } );
        join_tenant( $platform, $user, $role, 'loc_mgmt' ) if $role;
        $platform->db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', 'loc_mgmt', $user->id ) if $is_here;
        return $user;
    };
    my $nameless = $person->( parent => 'admin' );
    $db->delete( 'user_profiles', { user_id => $nameless->id } );
    my @cases = (
        [ 'a parent elsewhere who is an admin here',           $person->( parent => 'admin' ), 1 ],
        [ 'a parent elsewhere who is on the staff here',       $person->( parent => 'staff' ), 1 ],
        [ 'an admin whose name is not known',                  $nameless,                      1 ],
        [ 'an account of this tenant alone, on the staff',     $existing_user,                 1 ],
        [ 'somebody of the staff elsewhere who is a parent here', $person->( staff => 'parent' ), 0 ],
        [ 'somebody who is no longer on the staff',            $person->( staff => undef ),    0 ],
        [ 'an operator, who acts for the tenant',              $person->( admin => undef, 0 ), 0 ],
    );
    for my $case (@cases) {
        my ( $who, $user, $is_offered ) = @$case;
        my $run = $workflow->new_run($db);
        $run->update_data( $db, { location_pending => { name => 'Contact place ' . $user->username, address_info => {}, time_zone => 'America/New_York' } } );
        my ($shown) = grep { $_->{id} eq $user->id } $step->prepare_template_data( $db, $run )->{candidates}->@*;
        my $said = $step->process( $db, { contact_mode => 'existing', contact_id => $user->id }, $run );
        is $shown ? 1 : 0, $is_offered, "$who: " . ( $is_offered ? 'offered' : 'not offered' );
        is $said->{errors} ? 0 : 1, $is_offered, 'and the step takes whom the page offers';
        ok length $shown->{name}, 'with something to call them' if $shown;
    }
};

subtest 'a new contact whose address is known here is told what is true' => sub {
    my $platform = $tdb->db;
    my $step     = $workflow->get_step( $db, { slug => 'select-contact' } );
    my $boss     = Registry::DAO::User->create( $platform->db, { username => 'told_boss', name => 'Told Boss', email => 'told_boss@role.test', user_type => 'admin' } );
    my $member   = sub ( $name, $type, $role ) {
        my $user = Registry::DAO::User->create( $platform->db, { username => "told_$name", name => "Told $name", email => "told_$name\@role.test", user_type => $type } );
        join_tenant( $platform, $user, $role, 'loc_mgmt' ) if $role;
        $platform->db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', 'loc_mgmt', $user->id );
        return Registry::DAO::User->find( $db, { id => $user->id } );
    };
    my $told = sub ($user) {
        my $run = $workflow->new_run($db);
        $run->update_data( $db, { location_pending => { name => 'Told place', address_info => {}, time_zone => 'America/New_York' } } );
        return $step->process( $db, { contact_mode => 'new', contact_name => 'Again', contact_email => uc $user->email }, $run )->{errors}[0];
    };
    my $on_people = sub ($user) { scalar grep { $_->id eq $user->id } Registry::DAO::User->people($db) };
    my $cannot    = sub ($user) { uc( $user->email ) . ' belongs to an account here that is not on the staff, so it cannot be a new contact. ' };

    my $works = $member->( works => 'staff', 'staff' );
    like $told->($works), qr/already exists\. Pick them from the existing-contact list instead\./, 'one who is in the list';

    # The role select of the People page is what takes somebody off the staff, and the page lists them no more.
    my $left = $member->( left => 'staff', 'staff' );
    $left->change_role( $db, 'parent', $boss->id );
    ok !$on_people->($left), 'who left the staff is not on the People page';
    is $told->($left), $cannot->($left) . 'Choose somebody from the list, or give another email address.', 'so they are not sent there';

    my $odd = $member->( odd => 'staff', 'parent' );
    ok $on_people->($odd), 'who began on a staff elsewhere is on it';
    is $told->($odd), $cannot->($odd) . 'On the People page you can change their role to Staff. Then choose them from the list.', 'so they are';
    $odd->change_role( $db, 'staff', $boss->id );
    like $told->($odd), qr/Pick them from the existing-contact list/, 'and that is all it takes';

    my $gone = $member->( gone => 'staff', undef );
    is $told->($gone), $cannot->($gone) . 'Choose somebody from the list, or give another email address.', 'whom the page lists and cannot change is not sent there';
};

subtest 'contact step picks an existing user and creates the location' => sub {
    require_ok 'Registry::DAO::WorkflowSteps::LocationContact';

    my $step = Registry::DAO::WorkflowStep->find($db, {
        workflow_id => $workflow->id, slug => 'select-contact',
    });
    my $run = $workflow->new_run($db);
    $run->update_data($db, {
        location_pending => {
            name         => 'Studio A',
            slug         => 'studio_a',
            address_info => { city => 'Orlando' },
            capacity     => 10,
            time_zone    => 'America/New_York',
        },
    });

    # Only those whom the page offers are taken.
    my $parent = Registry::DAO::User->create($db, { username => 'contact_parent', name => 'A Parent', email => 'contact_parent@test.local', user_type => 'parent' });
    ok !( grep { $_->{id} eq $parent->id } $step->prepare_template_data($db, $run)->{candidates}->@* ), 'the page does not offer a parent';
    for my $other ( $parent->id, '00000000-0000-0000-0000-000000000000', 'junk', '', [ ( $existing_user->id ) x 2 ] ) {
        my $refused = $step->process($db, { contact_mode => 'existing', contact_id => $other }, $run);
        is_deeply $refused->{errors}, ['Choose the contact person from the list, or add a new one'], 'anybody else is refused in words';
        is( Registry::DAO::Location->find($db, { name => 'Studio A' }), undef, 'and no location is saved' );
    }

    my $result = $step->process($db, {
        contact_mode => 'existing',
        contact_id   => $existing_user->id,
    }, $run);
    ok(!$result->{errors}, 'no errors on existing-user path')
        or diag(explain($result));
    is($result->{next_step}, 'complete', 'advances to complete');

    my $created = Registry::DAO::Location->find($db, { name => 'Studio A' });
    ok($created, 'location created in DB');
    is($created->contact_person_id, $existing_user->id,
       'contact_person_id set to the existing user');
};

subtest 'contact step creates a new user inline when asked' => sub {
    my $step = Registry::DAO::WorkflowStep->find($db, {
        workflow_id => $workflow->id, slug => 'select-contact',
    });
    my $run = $workflow->new_run($db);
    $run->update_data($db, {
        location_pending => {
            name         => 'Studio B',
            slug         => 'studio_b',
            address_info => {},
            capacity     => 8,
            time_zone    => 'America/New_York',
        },
    });

    my $result = $step->process($db, {
        contact_mode  => 'new',
        contact_name  => 'Brand New Person',
        contact_email => 'brandnew@test.local',
    }, $run);
    ok(!$result->{errors}, 'no errors on new-user path')
        or diag(explain($result));
    is($result->{next_step}, 'complete', 'advances to complete');

    my $created_loc = Registry::DAO::Location->find($db, { name => 'Studio B' });
    ok($created_loc, 'location created');
    my $new_user = Registry::DAO::User->find($db, { email => 'brandnew@test.local' });
    ok($new_user, 'new user created inline');
    is($created_loc->contact_person_id, $new_user->id,
       'location links to the newly-created user');
};

subtest 'contact step surfaces friendly error when email already exists' => sub {
    my $step = Registry::DAO::WorkflowStep->find($db, {
        workflow_id => $workflow->id, slug => 'select-contact',
    });
    my $run = $workflow->new_run($db);
    $run->update_data($db, {
        location_pending => { name => 'Studio D', slug => 'studio_d',
                              address_info => {}, capacity => 5,
                              time_zone => 'America/New_York' },
    });

    my $result = $step->process($db, {
        contact_mode  => 'new',
        contact_name  => 'Another Person',
        contact_email => $existing_user->email,
    }, $run);
    ok($result->{errors}, 'rejects duplicate email');
    ok((any { /already exists/i } @{$result->{errors}}),
       'error mentions existing user');

    $result = $step->process($db, {
        contact_mode  => 'new',
        contact_name  => 'Another Person',
        contact_email => ' ' . uc($existing_user->email) . ' ',
    }, $run);
    like($result->{errors}[0], qr/Pick them from the existing-contact list/, 'also in other capitals and with spaces');

    $result = $step->process($db, {
        contact_mode  => 'new',
        contact_name  => 'Capital Person',
        contact_email => ' Capital.Person@Test.local ',
    }, $run);
    ok(!$result->{errors}, 'a new address with capitals is taken') or diag(explain($result));
    my $capital = Registry::DAO::User->find($db, { email => 'capital.person@test.local' });
    is($capital->email, 'Capital.Person@Test.local', 'and kept as typed');
    is($capital->username, 'capital.person', 'with a username made from what is before the @');
};

subtest 'contact step rejects new-user without required fields' => sub {
    my $step = Registry::DAO::WorkflowStep->find($db, {
        workflow_id => $workflow->id, slug => 'select-contact',
    });
    my $run = $workflow->new_run($db);
    $run->update_data($db, {
        location_pending => { name => 'Studio C', slug => 'studio_c',
                              address_info => {}, capacity => 1 },
    });

    my $result = $step->process($db, {
        contact_mode => 'new',
        # name and email missing
    }, $run);
    ok($result->{errors}, 'rejects missing new-user fields');
};

subtest 'editing a location updates it and keeps the same row' => sub {
    my $details_step = Registry::DAO::WorkflowStep->find($db, {
        workflow_id => $workflow->id, slug => 'location-details',
    });
    my $contact_step = Registry::DAO::WorkflowStep->find($db, {
        workflow_id => $workflow->id, slug => 'select-contact',
    });

    my $run = $workflow->new_run($db);
    $run->update_data($db, { editing_location_id => $seeded_location->id });

    $details_step->process($db, {
        name     => 'Dr Phillips Elementary (Renamed)',
        city     => 'Orlando',
        capacity => 30,
        time_zone => 'America/Los_Angeles',
    }, $run);
    $contact_step->process($db, {
        contact_mode => 'existing',
        contact_id   => $existing_user->id,
    }, $run);

    my $updated = Registry::DAO::Location->find($db, { id => $seeded_location->id });
    is($updated->name, 'Dr Phillips Elementary (Renamed)', 'name updated');
    is($updated->capacity, 30, 'capacity updated');
    is($updated->time_zone, 'America/Los_Angeles', 'time zone updated');
};

# What the subtests below share: a location of its own, a run that edits it, and the two steps
# that save it, answered as the form sends them.
sub stored_location (%columns) {
    state $n = 0;
    return Registry::DAO::Location->create($db, {
        name => 'Annex ' . ++$n, time_zone => 'America/New_York', %columns,
    });
}

sub run_editing ($location) {
    my $run = $workflow->new_run($db);
    $run->update_data($db, { editing_location_id => $location->id }) if $location;
    return $run;
}

sub details_step { $workflow->get_step($db, { slug => 'location-details' }) }

sub answer_details ($run, %sent) {
    return $run->process($db, details_step(),
        { name => 'Annex', time_zone => 'America/New_York', %sent });
}

sub answer_contact ($run) {
    my $result = $run->process($db, $workflow->get_step($db, { slug => 'select-contact' }),
        { contact_mode => 'existing', contact_id => $existing_user->id });
    is $result->{errors}, undef, 'the contact step saves the location';
}

# Edits $location through both steps and gives back the stored row.
sub saved ($location, %sent) {
    my $run = run_editing($location);
    is answer_details($run, name => $location->name, %sent)->{errors}, undef, 'the details are accepted';
    answer_contact($run);
    return Registry::DAO::Location->find($db, { id => $location->id });
}

my %PLACE = (
    street_address => '100 River Rd', city => 'Orlando', state => 'FL', postal_code => '32819',
);
my $COORDINATES = { lat => 28.45, lng => -81.47 };

subtest 'an address keeps what the form does not ask for' => sub {
    my %unasked = (
        coordinates => $COORDINATES,
        entrance    => { side => "caf\x{e9}", steps => [ 1, 2 ], ramp => undef },
    );
    my $location = stored_location(address_info => { %PLACE, %unasked });

    my $saved = saved($location, %PLACE, name => 'Riverside Annex');
    is $saved->name, 'Riverside Annex', 'the name changed';
    is_deeply $saved->address_info, { %PLACE, %unasked }, 'coordinates and an unknown key are kept';
};

subtest 'coordinates go when the place changes' => sub {
    my %stored = ( %PLACE, country => 'USA', unit => '4' );
    my %other  = (
        street_address => '7 Lake St', city => 'Tampa', state => 'GA', postal_code => '33601', country => 'Canada',
    );

    # [ what happened, what is stored, what is sent, whether the coordinates are kept ]
    my @cases = (
        [ 'nothing changed',         \%stored, {%stored}, 1 ],
        [ 'the unit changed',        \%stored, { %stored, unit => '5' }, 1 ],
        [ 'the unit cleared',        \%stored, { %stored, unit => '' }, 1 ],
        [ 'the unit not sent',       \%stored, {%stored{ keys %other }}, 1 ],
        [ 'no part of it sent',      \%stored, {}, 1 ],
        [ 'capitals changed',        \%stored, { %stored, city => 'orlando' }, 0 ],
    );
    for my $part (sort keys %other) {
        my %without = %stored{ grep { $_ ne $part } keys %stored };
        push @cases,
            [ "$part changed",               \%stored,  { %stored, $part => $other{$part} }, 0 ],
            [ "$part cleared",               \%stored,  { %stored, $part => '' }, 0 ],
            [ "$part only spaces",           \%stored,  { %stored, $part => '  ' }, 0 ],
            [ "$part not sent",              \%stored,  \%without, 1 ],
            [ "$part with a space after it", \%stored,  { %stored, $part => "$stored{$part} " }, 1 ],
            [ "$part with a space before",   \%stored,  { %stored, $part => " $stored{$part}" }, 1 ],
            [ "$part stored with a space",   { %stored, $part => "$stored{$part} " }, {%stored}, 1 ],
            [ "$part given where none was",  \%without, {%stored}, 0 ],
            [ "$part blank, none stored",    \%without, { %stored, $part => '' }, 1 ],
            [ "$part spaces, none stored",   \%without, { %stored, $part => ' ' }, 1 ],
            [ "$part blank, blank stored",   { %stored, $part => '' }, { %stored, $part => '' }, 1 ];
    }

    for my $case (@cases) {
        my ($what, $address, $sent, $kept) = @$case;
        my $run = run_editing(stored_location(address_info => { %$address, coordinates => $COORDINATES }));
        answer_details($run, %$sent);

        my %expected = map { $_ => trim $sent->{$_} } grep { $sent->{$_} =~ /\S/ } keys %$sent;
        $expected{coordinates} = $COORDINATES if $kept;
        is_deeply $run->data->{location_pending}{address_info}, \%expected,
            "$what: coordinates " . ($kept ? 'kept' : 'dropped');
    }
};

subtest 'country and unit are offered' => sub {
    my $offered = sub ($location) {
        my $data = details_step()->prepare_template_data($db, run_editing($location));
        return [ $data->@{qw(country unit)} ];
    };
    is_deeply $offered->(stored_location(address_info => { %PLACE, country => 'Canada', unit => '4B' })),
        [ 'Canada', '4B' ], 'those of the location being edited';
    is_deeply $offered->(stored_location(address_info => {%PLACE})), [ '', '' ], 'blank for one without them';
    is_deeply $offered->(undef), [ '', '' ], 'blank for a new location';
};

subtest 'a location with no address' => sub {
    my @parts = qw(street_address city state postal_code country unit);
    my @warnings;
    local $SIG{__WARN__} = sub { push @warnings, @_ };
    for my $address ({}, { city => undef }, { map { $_ => undef } @parts }) {
        my $what = keys(%$address) . ' null parts';

        my $offered = details_step()->prepare_template_data($db, run_editing(stored_location(address_info => {%$address})));
        is_deeply [ $offered->@{@parts} ], [ ('') x @parts ], "$what: every part offered blank";

        is_deeply saved(stored_location(address_info => {%$address}), map { $_ => '' } @parts)->address_info,
            {}, "$what: sent blank, nothing is stored";
        is_deeply saved(stored_location(address_info => {%$address}), city => 'Orlando', state => '')->address_info,
            { city => 'Orlando' }, "$what: only what was sent is stored";
    }
    is_deeply \@warnings, [], 'no warnings';
};

subtest 'a cleared capacity is cleared' => sub {
    is saved(stored_location(capacity => 25), capacity => '')->capacity, undef, 'sent blank';
    is saved(stored_location(capacity => 25), capacity => ' ')->capacity, undef, 'sent as a space';
    is saved(stored_location(capacity => 25))->capacity, 25, 'not sent';
    is saved(stored_location(capacity => 25), capacity => '40')->capacity, 40, 'a new number';
    is saved(stored_location(capacity => 25), capacity => '40 ')->capacity, 40, 'a new number and a space';
    is saved(stored_location(), capacity => '')->capacity, undef, 'blank where none was';
};

my %SENTENCE = (
    name      => 'Location name is required',
    capacity  => 'Capacity must be a positive integer',
    time_zone => 'Choose the time zone this location is in',
);
my $TAKEN = 'Another location has this name. Give this one its own.';
my $TAKEN_SINCE = 'Another location now has this name, so nothing was saved. '
    . "Go back to the location's details and give this one another name.";

# Answers the details step with %sent, which it must refuse for @fields, in that order.
sub refused_for ($what, $fields, %sent) {
    my $run    = run_editing(undef);
    my $result = answer_details($run, %sent);
    is_deeply $result->{field_errors}, { %SENTENCE{@$fields} }, "$what: the error is beside its field";
    is_deeply $result->{errors}, [ @SENTENCE{@$fields} ], "$what: and in the list";
    ok !exists $run->data->{location_pending}, "$what: nothing is pending";
}

subtest 'each error names its field' => sub {
    refused_for('a blank name', ['name'], name => '');
    refused_for('a name of spaces', ['name'], name => '  ');
    refused_for("capacity '$_'", ['capacity'], capacity => $_)
        for '0', '-5', '12.5', '1e2', '1,000', 'about 20';
    refused_for('capacity in full-width digits', ['capacity'], capacity => "\x{ff12}\x{ff10}");
    refused_for('capacity in Arabic digits', ['capacity'], capacity => "\x{662}\x{660}");
    refused_for('capacity in digits of two kinds', ['capacity'], capacity => "2\x{ff10}");
    refused_for('no time zone', ['time_zone'], time_zone => '');
    refused_for('a time zone in small letters', ['time_zone'], time_zone => 'america/new_york');
    refused_for('all three', [qw(name capacity time_zone)],
        name => '', capacity => 'about 20', time_zone => 'new york');
};

subtest 'a capacity too large to store' => sub {
    refused_for('a phone number', ['capacity'], capacity => '99999999999');
    refused_for('one more than fits', ['capacity'], capacity => '2147483648');
    refused_for('a very long number', ['capacity'], capacity => '9' x 100_000);
    is saved(stored_location(), capacity => '2147483647')->capacity, 2147483647, 'the largest that fits is stored';
};

subtest 'going back and changing it again' => sub {
    my %address = ( %PLACE, coordinates => $COORDINATES );
    my %old     = ( %PLACE, capacity => '20' );
    my %new     = ( %PLACE, street_address => '7 Lake St', capacity => '' );

    my $answer_twice = sub ($first, $second) {
        my $location = stored_location(address_info => {%address}, capacity => 25);
        my $run      = run_editing($location);
        answer_details($run, name => $location->name, %$_) for $first, $second;
        my $pending = $run->data->{location_pending};
        answer_contact($run);
        return $pending, Registry::DAO::Location->find($db, { id => $location->id });
    };

    my ($pending, $saved) = $answer_twice->(\%new, \%old);
    is_deeply $pending->{address_info}, \%address, 'the old street again: only that answer is in the run';
    is_deeply $saved->address_info, \%address, 'its coordinates are kept';
    is $saved->capacity, 20, 'and the capacity is the last one';

    my %moved = ( %PLACE, street_address => '7 Lake St' );
    ($pending, $saved) = $answer_twice->(\%old, \%new);
    is_deeply $pending->{address_info}, \%moved, 'a new street last: only that answer is in the run';
    is_deeply $saved->address_info, \%moved, 'the coordinates are dropped';
    is $saved->capacity, undef, 'and the capacity is cleared';
};

subtest 'a name another location has' => sub {
    my $has = stored_location(name => 'Lakeside Hall');
    my $own = stored_location(name => 'Lakeside Barn');
    my $answer = sub ($location, %sent) {
        my $run = run_editing($location);
        return answer_details($run, %sent), $run->data->{location_pending};
    };

    # [ what is typed, whether a new location may have it, whether one being edited may ]. One being
    # edited is refused only the name as typed, which the database wants unique. A new one is also
    # refused a name that differs only in capitals or spaces.
    for my $case (
        [ 'Lakeside Hall',  0, 0 ],
        [ 'lakeside hall',  0, 1 ],
        [ 'Lakeside  Hall', 0, 1 ],
        [ 'Lakeside Hall ', 0, 1 ],
        [ ' lakeside hall', 0, 1 ],
        [ 'Lakeside_Hall',  1, 1 ],
        [ 'Lakeside Halls', 1, 1 ],
      )
    {
        my ($name, @free) = @$case;
        for my $location (undef, $own) {
            my $what = ($location ? 'edited' : 'new') . " '$name'";
            my ($result, $pending) = $answer->($location, name => $name);
            if (shift @free) {
                is $result->{errors}, undef, "$what: accepted";
                # The database agrees, or this dies.
                my $tx = $db->begin;
                $location
                    ? $location->update($db, { name => $name })
                    : Registry::DAO::Location->create($db, { name => $name, time_zone => 'America/New_York' });
            }
            else {
                is_deeply $result->{errors}, [$TAKEN], "$what: refused";
                is_deeply $result->{field_errors}, { name => $TAKEN }, "$what: beside the name";
                is $pending, undef, "$what: nothing is pending";
            }
        }
    }
    is saved($own, name => 'Lakeside Barn', capacity => '12')->capacity, 12, 'its own name is kept';

    my ($result) = $answer->(undef, name => 'Lakeside Hall', capacity => '0', time_zone => '');
    is_deeply $result->{errors}, [ $TAKEN, @SENTENCE{qw(capacity time_zone)} ], 'told with the other errors';

    # Taken after the details were accepted, by the time the contact step saves.
    my $people = sub { $db->select('users', 'count(*)')->array->[0] };
    my $n      = 0;
    for my $location (undef, $own) {
        # A new location also meets one whose name differs only in capitals.
        for my $taken ('Boat House', $location ? () : 'boat house') {
            $n++;
            for my $contact (
                { contact_mode => 'existing', contact_id => $existing_user->id },
                { contact_mode => 'new', contact_name => 'Robin', contact_email => "robin$n\@test.local" },
              )
            {
                my $what = ($location ? 'edited' : 'new') . ", '$taken' taken meanwhile, $contact->{contact_mode} contact";
                my $run  = run_editing($location);
                is answer_details($run, name => 'Boat House')->{errors}, undef, "$what: the details are accepted";
                my $other  = stored_location(name => $taken);
                my $before = $people->();

                my $step   = $workflow->get_step($db, { slug => 'select-contact' });
                my $result = eval { $run->process($db, $step, $contact) } // { died => $@ };
                is_deeply $result, { errors => [$TAKEN_SINCE] }, "$what: refused";
                is $people->(), $before, "$what: no contact person is created";
                ok $run->data->{location_pending}, "$what: the answers are still in the run";

                $other->update($db, { name => 'Other ' . $other->id, slug => $other->id });
                is $run->process($db, $step, $contact)->{errors}, undef, "$what: saved once the name is free";
                my $saved = Registry::DAO::Location->find($db, { name => 'Boat House' });
                $saved->update($db, { name => 'Saved ' . $run->id, slug => $run->id });
            }
        }
    }
};

subtest 'a name taken at the same moment' => sub {
    # Another connection adds a location of that name, and commits half a second later.
    my $other = Registry::DAO->new(url => $tdb->uri, schema => 'loc_mgmt')->db;
    for my $taken ('Dock House', 'dock  house') {
        my $run = run_editing(undef);
        is answer_details($run, name => 'Dock House')->{errors}, undef, "'$taken': the details are accepted";

        my $done;
        $other->query(q{
            WITH added AS (INSERT INTO locations (name, slug, time_zone) VALUES (?, 'dock_house', 'America/New_York') RETURNING id)
            SELECT pg_sleep(0.5) FROM added
        }, $taken, sub ($db, $err, $results) { $done = $err || 'added' });
        my $writing = q{SELECT 1 FROM pg_locks WHERE relation = 'locations'::regclass AND mode = 'RowExclusiveLock'};
        my $by = time + 10;    # a slow machine can miss it; the name is taken all the same
        1 until $db->query($writing)->rows || time > $by;

        my $result = eval {
            $run->process($db, $workflow->get_step($db, { slug => 'select-contact' }),
                { contact_mode => 'existing', contact_id => $existing_user->id });
        } // { died => $@ };
        is_deeply $result, { errors => [$TAKEN_SINCE] }, "'$taken': refused";

        my $limit = Mojo::IOLoop->timer(30 => sub { $done //= 'not saved in 30 seconds' });
        Mojo::IOLoop->one_tick until $done;
        Mojo::IOLoop->remove($limit);
        is $done, 'added', "'$taken': the other location is saved";
        $db->delete('locations', { name => $taken });
    }
};

subtest 'a name a renamed location had is free' => sub {
    my $add = sub ($name) {
        my $run = run_editing(undef);
        is answer_details($run, name => $name)->{errors}, undef, "'$name' is accepted";
        answer_contact($run);
        return Registry::DAO::Location->find($db, { name => $name });
    };
    my $first = $add->('Old Barn');
    is $first->slug, 'old_barn', 'the first has the plain slug';
    is saved($first, name => 'New Barn')->slug, 'old_barn', 'renamed, it keeps its slug';

    my $second = $add->('Old Barn');
    is $second->slug, 'old_barn_2', 'the second gets a free one';
    saved($second, name => 'Newer Barn');
    is $add->('Old Barn')->slug, 'old_barn_3', 'and so does the third';
    is $add->('Old Barn 2')->slug, 'old_barn_2_2', 'a slug given out this way is not given twice';
};

subtest 'going back shows what was answered' => sub {
    my $location = stored_location(address_info => { %PLACE, unit => '4' }, capacity => 25);
    my %answer   = ( %PLACE, name => 'Dockside', city => 'Tampa', capacity => '', time_zone => 'America/Chicago' );
    for my $editing ($location, undef) {
        my $run = run_editing($editing);
        answer_details($run, %answer);
        my $offered = details_step()->prepare_template_data($db, $run);
        is_deeply { map { $_ => $offered->{$_} // '' } keys %answer, 'unit', 'editing' },
            { %answer, unit => '', editing => $editing ? 1 : 0 },
            $editing ? 'editing a location' : 'a new location';
    }
    my $run = run_editing($location);
    answer_details($run, name => 'Dockside');
    is details_step()->prepare_template_data($db, $run)->{capacity}, 25, 'a capacity that was not sent is the stored one';
};

subtest 'a field sent twice' => sub {
    my $saved = saved(stored_location(),
        name => [ 'First Name', 'Last Name' ], capacity => [ '10', '20' ], time_zone => [ '', 'America/Chicago' ],
        street_address => [ '100 River Rd', '7 Lake St' ], city => [ 'Orlando', 'Tampa' ], state => [ 'FL', '' ],
        postal_code => [ '', '33601' ], country => [ 'USA', 'Canada' ], unit => [ '4', '5' ]);
    is_deeply $saved->address_info,
        { street_address => '7 Lake St', city => 'Tampa', postal_code => '33601', country => 'Canada', unit => '5' },
        'the last of each part of the address counts';
    is_deeply [ $saved->name, $saved->capacity, $saved->time_zone ], [ 'Last Name', 20, 'America/Chicago' ],
        'and of every other field';
};

done_testing();
