# ABOUTME: What a tenant has on sale, read once: the programs with a session still to be bought, and their choices.
# ABOUTME: Narrows that one read by what a page's author and then a visitor chose, with no further query.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::ProgramCatalog {
    use Carp qw(croak);
    use DateTime;
    use Storable qw(dclone);
    use Registry::Utility::PriceFormat qw(format_price);
    use Registry::DAO::OfferVersion;
    use Registry::DAO::Project;
    use Registry::DAO::ProgramType;
    use Registry::DAO::Resource;

    # Both are plain data, so that every answer can be a copy of its own.
    field $sessions      :param;    # every session on sale, its project not yet an object
    field $program_types :param;    # slug => the type's fields, or undef for a slug with no row

    # Reads what is on sale in $db's schema.
    sub on_sale ( $class, $db ) {
        $db = $db->db if $db isa Registry::DAO;
        my $sessions = _sessions_on_sale($db);
        my %types;
        for my $slug ( grep { defined } map { $_->{project}{program_type_slug} } @$sessions ) {
            next if exists $types{$slug};
            my $type = Registry::DAO::ProgramType->find_by_slug( $db, $slug );
            $types{$slug} = $type && { map { $_ => $type->$_ } qw( id slug name config created_at updated_at ) };
        }
        return $class->new( sessions => $sessions, program_types => \%types );
    }

    # The words announcing conditional prices, by the condition that gives each.
    my %CONDITION_WORDS = ( family_holds_entitlement => 'Sibling', before => 'early-bird' );

    # Every session of a published program that is still on sale and that some
    # current version buys, each { project, location_id, location, resource_id,
    # name (its title), first_day, last_day, weekdays, start, free, waitlist, from_cents,
    # from_price, conditions_words, checkout_url }, by first day then name. A
    # session is a resource with days (Resource->on_sale); the days are shown
    # in its first day's location's zone.
    sub _sessions_on_sale ($db) {
        my $days = $db->query(q{
            SELECT r.id AS resource_id, } . Registry::DAO::Resource->title_sql . q{ AS name, r.waitlist,
                   p.id AS project_id, p.name AS project_name, p.slug AS project_slug, p.notes AS project_notes,
                   p.program_type_slug, p.metadata AS project_metadata,
                   p.created_at AS project_created_at, p.updated_at AS project_updated_at,
                   e.location_id, l.name AS location_name, l.slug AS location_slug,
                   to_char(e.time AT TIME ZONE l.time_zone, 'YYYY-MM-DD') AS day,
                   to_char(e.time AT TIME ZONE l.time_zone, 'HH24:MI') AS start,
                   to_char(e.time AT TIME ZONE l.time_zone, 'Dy') AS weekday
              FROM events e
              JOIN resources r ON r.id = e.session_resource_id
              JOIN projects p ON p.id = e.project_id
              JOIN locations l ON l.id = e.location_id
             WHERE p.status = 'published'
             ORDER BY e.time
        })->expand->hashes;

        my ( %by_resource, @order );
        for my $day (@$days) {
            push @order, $day->{resource_id} unless $by_resource{ $day->{resource_id} };
            push @{ $by_resource{ $day->{resource_id} } }, $day;
        }

        # shortcut: about seven queries per session on sale (version choice, free seats,
        # waitlist, conditions), fine for a tenant's dozens; batch them per page past a few hundred.
        my $at = DateTime->now->iso8601 . 'Z';
        my @sessions;
        for my $id (@order) {
            my @days = @{ $by_resource{$id} };
            my $row  = $days[0];
            my $resource = Registry::DAO::Resource->find( $db, { id => $id } );
            next unless $resource->on_sale($db);

            my @versions = map { $_->{version} }
                Registry::DAO::OfferVersion->choosable_for( $db, $id, { at => $at } )->@*;
            next unless @versions;

            my ($from) = grep { !@{ $_->conditions } } @versions;
            my %announced = map { $CONDITION_WORDS{ $_->{kind} } => 1 }
                grep { $CONDITION_WORDS{ $_->{kind} } }
                map  { @{ $_->conditions } }
                grep { @{ $_->conditions } && $_->could_be_chosen( $db, $at ) } @versions;
            my @words = grep { $announced{$_} } map { $CONDITION_WORDS{$_} } qw( family_holds_entitlement before );

            my %seen;
            push @sessions, {
                project => {
                    id                => $row->{project_id},
                    name              => $row->{project_name},
                    slug              => $row->{project_slug},
                    notes             => $row->{project_notes},
                    program_type_slug => $row->{program_type_slug},
                    metadata          => $row->{project_metadata} || {},
                    created_at        => $row->{project_created_at},
                    updated_at        => $row->{project_updated_at},
                },
                location_id      => $row->{location_id},
                location         => $row->{location_name},
                resource_id      => $id,
                name             => $row->{name},
                first_day        => $row->{day},
                last_day         => $days[-1]{day},
                weekdays         => [ grep { !$seen{$_}++ } map { $_->{weekday} } @days ],
                start            => $row->{start},
                free             => $resource->free_for_public($db),
                waitlist         => ( $resource->waitlist->{kind} // '' ) eq 'queue' ? 1 : 0,
                from_cents       => $from ? $from->price_cents : undef,
                from_price       => $from ? format_price( $from->price_cents, $from->currency ) : undef,
                conditions_words => @words
                    ? ucfirst( join( ' and ', @words ) ) . ' prices available'
                    : undef,
                checkout_url     => '/session-checkout',
            };
        }
        return [ sort { $a->{first_day} cmp $b->{first_day} || $a->{name} cmp $b->{name} } @sessions ];
    }

    # Whether session $s is at location $location and of type $type; undef asks neither.
    sub _is_of ( $s, $location, $type ) {
        return ( !defined $location || $s->{location_id} eq $location )
            && ( !defined $type || ( $s->{project}->program_type_slug // '' ) eq $type );
    }

    # The programs on sale that a visitor's $filters leave, and the choices the
    # filters offer: { programs, grouped_programs, filter_locations,
    # filter_program_types }. $filters may hold location (an id), program_type
    # (a slug), date_from and date_to (YYYY-MM-DD). $only is what the author of a
    # page chose, a location and a program_type: what is outside it is treated as
    # not on sale. A key of $only with nothing in it dies, and never means all.
    method for_public ( $filters = {}, $only = {} ) {
        for my $key ( sort keys %$only ) {
            croak "no choice called $key" unless $key eq 'location' || $key eq 'program_type';
            croak "the $key choice is blank or not a string"
                if ref $only->{$key} || ( $only->{$key} // '' ) !~ /\S/;
        }

        my ( $copy, $types ) = @{ dclone( [ $sessions, $program_types ] ) };
        $_->{project} = Registry::DAO::Project->new( $_->{project}->%* ) for @$copy;
        my @offered = grep { _is_of( $_, $only->{location}, $only->{program_type} ) } @$copy;

        # The filter options come from everything on sale that the author left, not
        # from what the visitor's filters left.
        my %locations = map { $_->{location_id} => { id => $_->{location_id}, name => $_->{location} } } @offered;
        my %type_of = map { $_ => $types->{$_} ? Registry::DAO::ProgramType->new( $types->{$_}->%* ) : undef }
            grep { defined } map { $_->{project}->program_type_slug } @offered;

        # Only a plain date filters; anything else is ignored.
        my ( $from, $to ) = map { ( $filters->{$_} // '' ) =~ /\A\d{4}-\d\d-\d\d\z/a ? $filters->{$_} : undef }
            qw( date_from date_to );

        my @shown = grep {
            _is_of( $_, $filters->{location} || undef, $filters->{program_type} || undef )
         && ( !$from || $_->{first_day} ge $from )
         && ( !$to   || $_->{last_day} le $to )
        } @offered;

        my %programs;
        for my $s (@shown) {
            my $program = $programs{ $s->{project}->id } ||= {
                project      => $s->{project},
                program_type => $s->{project}->program_type_slug
                    ? $type_of{ $s->{project}->program_type_slug }
                    : undef,
                sessions     => [],
            };
            push @{ $program->{sessions} }, $s;
        }

        my @sorted = sort { $a->{project}->name cmp $b->{project}->name } values %programs;

        # Group programs by program type for catalog display
        my %grouped;
        for my $prog (@sorted) {
            my $type_slug = $prog->{project}->program_type_slug || 'other';
            push @{$grouped{$type_slug}}, $prog;
        }

        my $filter_locations = [ sort { $a->{name} cmp $b->{name} } values %locations ];

        # Unlike a location's, the name of a type may be another's too.
        my $filter_program_types = [ sort { $a->{name} cmp $b->{name} || $a->{slug} cmp $b->{slug} }
            map { { slug => $_->slug, name => $_->name } } grep { defined } values %type_of ];

        return {
            programs             => \@sorted,
            grouped_programs     => \%grouped,
            filter_locations     => $filter_locations,
            filter_program_types => $filter_program_types,
        };
    }
}
