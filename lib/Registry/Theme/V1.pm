# ABOUTME: Version 1 of Registry's theme: the contract of each page, and the platform web components pages may use.
# ABOUTME: Its files are in themes/1. Registry::Theme reads both, and says what a contract and a component may hold.
use 5.42.0;

package Registry::Theme::V1;

use Registry::DAO::Location;
use Registry::DAO::ProgramCatalog;

# { $page_name => \%contract }, one for each file under themes/1/pages. The sentences of describe are shown to a
# tenant's admin who writes no code.
sub contracts ($class) {
    return {
        'location-management/location-details' => {
            title  => 'Location details',
            layout => 'workflow',
            values => ['location.heading'],
            lists  => ['time_zones'],
            forms  => {
                location => {
                    required => 1,
                    fields   => {
                        ( map { $_ => { required => 1 } } qw(name time_zone) ),
                        ( map { $_ => {} } qw(street_address city state postal_code country unit capacity) ),
                    },
                },
            },

            describe => {
                page   => 'Adding or changing a location',
                values => { 'location.heading' => 'The heading: "New Location" or "Edit Location".' },
                lists  => { time_zones => 'The time zones to choose from.' },
                fields => {
                    location => {
                        name           => 'What the location is called, such as Main Hall. No two locations can have the same name.',
                        time_zone      => 'The time zone of the location. Its class times are shown in this time zone.',
                        street_address => 'The street and the number of the building.',
                        unit           => 'The part of the building, such as a floor, a suite or a room number.',
                        city           => 'The town or city.',
                        state          => 'The state, province or region.',
                        postal_code    => 'The postal code, which is the ZIP code in the United States.',
                        country        => 'The country. Ask for it if you have locations in more than one.',
                        capacity       => 'How many people there is room for, as a whole number.',
                    },
                },
            },

            # What Registry::DAO::WorkflowSteps::LocationDetails prepares. A blank answer of a new location is
            # none, so that the page's default is shown. The others are what someone typed who comes back.
            data => sub ($step_data) {
                my @answers = grep { $step_data->{editing} || length $step_data->{$_} }
                    qw(name time_zone street_address city state postal_code country unit capacity);
                return {
                    values => { 'location.heading' => $step_data->{editing} ? 'Edit Location' : 'New Location' },
                    lists  => { time_zones => [ map { { value => $_, label => $_ } } @{ $step_data->{time_zones} } ] },
                    fields => { location => { %$step_data{@answers} } },
                };
            },

            # The same for nobody real: a new location, with an address that is invented and the time zones there are.
            example => sub ($db) {
                return {
                    editing        => 0,
                    time_zones     => Registry::DAO::Location->time_zones($db),
                    name           => 'Sample Hall',
                    time_zone      => 'America/New_York',
                    street_address => '1 Example Street',
                    unit           => 'Room 2',
                    city           => 'Sampleville',
                    state          => 'NY',
                    postal_code    => '00000',
                    country        => 'USA',
                    capacity       => 20,
                };
            },
        },
        'offer-withdrawal/choose' => {
            title      => 'Take back an offer',
            layout     => 'workflow',
            describe   => { page => 'Taking back an offer: the list' },
            components => { 'offer-choice' => { required => 1 } },
        },
        'offer-withdrawal/confirm' => {
            title      => 'Take back an offer',
            layout     => 'workflow',
            describe   => { page => 'Taking back an offer: before the button' },
            components => { 'offer-take-back' => { required => 1 } },
        },
        'offer-withdrawal/complete' => {
            title    => 'Done',
            layout   => 'workflow',
            values   => ['offer.outcome'],
            describe => {
                page   => 'Taking back an offer: done',
                values => { 'offer.outcome' => 'What was done: that the offer is off sale, or that it was removed.' },
            },

            # What Registry::DAO::WorkflowSteps::TakeBackOffer wrote. The page can be opened without it.
            data => sub ($step_data) {
                my $done  = $step_data->{taken_back} // {};
                my $again = $done->{can_be_version} ? 'To put it back on sale, go to Payments and press "Put it back on sale" below it.' : 'To sell it again, go to Payments and publish it as a new offer.';
                my %says = (
                    off_sale => "is off sale. Nobody new can get it, and whoever has it keeps what they have. $again",
                    remove   => 'was removed. It is no longer in your lists.',
                );
                my $says = $says{ $done->{action} // '' };
                return { values => { 'offer.outcome' => $says ? qq{"$done->{name}" $says} : 'No offer was taken back.' } };
            },
            example => sub ($db) { return { taken_back => { name => 'Sample offer', action => 'off_sale', can_be_version => true } } },
        },
        'tenant-storefront/program-listing' => {
            title      => 'Programs',
            layout     => 'app',
            frame      => 'full',
            describe   => { page => 'Front page: programs' },
            components => { 'family-home' => {}, 'program-list' => { required => 1 } },

            # The programs are the real ones. Read once here, as by the page's step, for every list on the page.
            example => sub ($db) { return { catalog => Registry::DAO::ProgramCatalog->on_sale($db) } },
        },
    };
}

# The class of each platform web component.
sub components ($class) { return qw( Registry::Theme::V1::FamilyHome Registry::Theme::V1::OfferChoice Registry::Theme::V1::OfferTakeBack Registry::Theme::V1::ProgramList ) }

# The names of the components that every page may use.
sub general ($class) { return }

1;
