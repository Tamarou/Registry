# ABOUTME: Version 1 of Registry's theme: the contract of each page, and the platform web components pages may use.
# ABOUTME: Its files are in themes/1. Registry::Theme reads both, and says what a contract and a component may hold.
use 5.42.0;

package Registry::Theme::V1;

# { $page_name => \%contract }, one for each file under themes/1/pages.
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

            # What Registry::DAO::WorkflowSteps::LocationDetails prepares. A new location has no answers, so that
            # the page's defaults are shown, until its form was accepted once, which takes a name.
            data => sub ($step_data) {
                my @answers     = qw(name time_zone street_address city state postal_code country unit capacity);
                my $has_answers = $step_data->{editing} || length $step_data->{name};
                return {
                    values => { 'location.heading' => $step_data->{editing} ? 'Edit Location' : 'New Location' },
                    lists  => { time_zones => [ map { { value => $_, label => $_ } } @{ $step_data->{time_zones} } ] },
                    fields => { $has_answers ? ( location => { %$step_data{@answers} } ) : () },
                };
            },
        },
    };
}

# The class of each platform web component.
sub components ($class) { return }

# The names of the components that every page may use.
sub general ($class) { return }

1;
