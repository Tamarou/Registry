# ABOUTME: Version 1 of the test theme: two pages and a platform web component, for tests of what shows a page.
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
            data => sub ($step_data) {
                return {
                    values => { 'probe.greeting' => $step_data->{greeting} // 'Good morning' },
                    lists  => { colors           => [ map { { value => lc, label => $_ } } qw(Red Green) ] },
                    fields => { probe            => $step_data->{answers} // {} },
                };
            },
        },
        'probe/full' => {
            title      => 'A full page',
            layout     => 'app',
            frame      => 'full',
            components => { 'probe-note' => { required => 1 } },
        },
    };
}

sub components ($class) { return ('Test::Registry::Theme::V1::ProbeNote') }

sub general ($class) { return }

1;
