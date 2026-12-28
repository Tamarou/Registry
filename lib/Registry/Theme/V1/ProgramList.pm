# ABOUTME: The platform web component program-list: the programs on sale, with lists to filter them and a way to register.
# ABOUTME: Its HTML is in themes/1/components/program-list.html.ep. A page may hold several, each with filters of its own.
use 5.42.0;
use Object::Pad;

use Registry::Theme::Component;

class Registry::Theme::V1::ProgramList :isa(Registry::Theme::Component) {
    use Registry::DAO::Location;
    use Registry::DAO::ProgramCatalog;
    use Registry::DAO::ProgramType;

    method name     { return 'program-list' }
    method describe { return 'The programs on sale. Visitors can narrow them down and register.' }
    method roles    { return 'everyone' }

    method options {
        return {
            location => { type => 'record', of => 'location', describe => 'Shows only the programs at this place.' },
            'program-type' => {
                type     => 'record',
                of       => 'program-type',
                describe => 'Shows only the programs of this type. Together with a location, only those that are both.',
            },
        };
    }

    # What a visitor may filter by. The first block on a page reads these names from the address, and block
    # number N the same with _N after them.
    my @FILTERS = qw(location program_type date_from date_to);
    my $FILTER  = join '|', @FILTERS;

    # The number of the block whose filter this name in an address is, or undef.
    my sub block_of ($name) { return $name =~ /\A(?:$FILTER)(?:_(?!1\z)([1-9][0-9]*))?\z/ ? $1 // 1 : undef }

    # What the page's author chose, as the catalog takes it, or undef when a record is gone.
    my sub chosen ( $db, $options ) {
        my %only;
        if ( defined( my $slug = $options->{location} ) ) {
            my $location = Registry::DAO::Location->find( $db, { slug => $slug } ) // return undef;
            $only{location} = $location->id;
        }
        if ( defined( my $slug = $options->{'program-type'} ) ) {
            my $type = Registry::DAO::ProgramType->find_by_slug( $db, $slug ) // return undef;
            $only{program_type} = $type->slug;
        }
        return \%only;
    }

    method data ( $db, $options, $request ) {
        my $only = chosen( $db, $options ) // return undef;
        my ( $query, $number, $count ) = $request->@{qw(query number count)};

        my %name    = map { $_ => $number > 1 ? "${_}_$number" : $_ } @FILTERS;
        my %filters = map { $_ => $query->{ $name{$_} } } grep { !exists $only->{$_} && length $query->{ $name{$_} } } @FILTERS;

        # The step has read what is on sale once, for every block on its page.
        my $catalog = $request->{step_data}{catalog} // Registry::DAO::ProgramCatalog->on_sale($db);
        my $found   = $catalog->for_public( \%filters, $only );

        my @lists = (
            { of => 'location', id => 'filter-location', label => 'Location', all => 'All Locations',
                choices => [ map { { value => $_->{id}, label => $_->{name} } } $found->{filter_locations}->@* ] },
            { of => 'program_type', id => 'filter-type', label => 'Program Type', all => 'All Types',
                choices => [ map { { value => $_->{slug}, label => $_->{name} } } $found->{filter_program_types}->@* ] },
        );

        my $groups = $found->{grouped_programs};
        return {
            path  => $request->{path},
            lists => [ map { { %$_, name => $name{ $_->{of} }, chosen => $filters{ $_->{of} } // '' } } grep { $_->{choices}->@* > 1 } @lists ],

            # A form sends only its own fields, so it carries what was chosen in the other blocks.
            others => [ map { { name => $_, value => $query->{$_} } }
                grep { my $block = block_of($_); $block && $block != $number && $block <= $count } sort keys %$query ],
            is_filtered => !!%filters,
            has_title   => $request->{has_title},
            groups      => [ map {
                my $type = $groups->{$_}[0]{program_type};
                { name => $type ? $type->name : ucfirst s/-/ /gr, programs => $groups->{$_} }
            } sort keys %$groups ],
        };
    }
}

1;
