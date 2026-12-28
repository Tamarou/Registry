# ABOUTME: Version 1 of the test theme: three pages and three platform web components, for tests of what shows a page.
# ABOUTME: Its files are in t/fixtures/themes/1. Get it with root => 't/fixtures/themes', namespace => 'Test::Registry::Theme'.
use 5.42.0;

package Test::Registry::Theme::V1;

sub contracts ($class) {
    return {
        'probe/plain' => {
            title       => 'A plain page',
            layout      => 'workflow',
            description => 'A page for tests, with a form.',
            values      => ['probe.greeting'],
            lists       => ['colors'],
            forms       => {
                probe => {
                    required => 1,
                    fields   => { name => { required => 1 }, color => {}, notes => {} },
                },
            },
            describe => {
                page   => 'The plain page',
                values => { 'probe.greeting' => 'The greeting: "Good morning", or another.' },
                lists  => { colors => 'The colors to choose from.' },
                fields => { probe => { name => 'Who is asking.', color => 'The color they like.', notes => 'What else they say.' } },
            },
            data => sub ($step_data) {
                return {
                    values => { 'probe.greeting' => $step_data->{greeting} // 'Good morning' },
                    lists  => { colors           => [ map { { value => lc, label => $_ } } qw(Red Green) ] },
                    fields => { probe            => $step_data->{answers} // {} },
                };
            },
            example => sub ($db) { return { greeting => 'Sample greeting', answers => { name => 'Sample Person' } } },
        },
        'probe/full' => {
            title      => 'A full page',
            layout     => 'app',
            frame      => 'full',
            describe   => { page => 'The full page' },
            components => { 'probe-note' => { required => 1 }, 'probe-answer' => {}, 'probe-admins' => {} },
        },

        # A step of a real workflow, whose address and .ep file this page takes over. The page leaves out the
        # country and the unit. A new location has no answers yet, only those given in its run.
        'location-management/location-details' => {
            title  => 'Location',
            layout => 'workflow',
            values => ['location.heading'],
            lists  => ['time_zones'],
            forms  => {
                location => {
                    required => 1,
                    fields   => {
                        ( map { $_ => { required => 1 } } qw(name time_zone) ),
                        ( map { $_ => {} } qw(street_address city state postal_code country unit capacity probe_box) ),
                    },
                },
            },
            describe => {
                page   => 'Adding a location, for tests',
                values => { 'location.heading' => 'The heading.' },
                lists  => { time_zones => 'The time zones to choose from.' },
                fields => { location => { map { $_ => "The $_ of the location." } qw(name time_zone street_address city state postal_code country unit capacity probe_box) } },
            },
            data => sub ($step_data) {
                my @stored = grep { exists $step_data->{$_} && ( $step_data->{editing} || length $step_data->{$_} ) }
                    qw(name time_zone street_address city state postal_code country unit capacity probe_box);
                return {
                    values => { 'location.heading' => $step_data->{editing} ? 'Edit Location' : 'New Location' },
                    lists  => { time_zones => [ map { { value => $_, label => $_ } } @{ $step_data->{time_zones} } ] },
                    fields => { location   => { %$step_data{@stored} } },
                };
            },
            example => sub ($db) { return { editing => 0, time_zones => ['UTC'], name => 'Sample Hall', time_zone => 'UTC' } },
        },
    };
}

sub components ($class) { return map {"Test::Registry::Theme::V1::$_"} qw(ProbeNote ProbeAnswer ProbeAdmins) }

sub general ($class) { return }

1;
