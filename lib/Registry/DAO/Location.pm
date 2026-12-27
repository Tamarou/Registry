use 5.42.0;
use Object::Pad;

class Registry::DAO::Location :isa(Registry::DAO::Object) {
    use Mojo::JSON qw(decode_json encode_json);

    field $id :param :reader = undef;
    field $name :param :reader = undef;
    field $slug :param :reader = undef;
    field $address_info :param :reader = {};
    field $metadata :param :reader = {};
    field $notes :param :reader = undef;
    field $capacity :param :reader = undef;
    field $contact_info :param :reader = {};
    field $contact_person_id :param :reader = undef;
    field $facilities :param :reader = {};
    field $latitude :param :reader = undef;
    field $longitude :param :reader = undef;
    field $time_zone :param :reader = undef;
    field $created_at :param :reader = undef;
    field $updated_at :param :reader = undef;

    sub table { 'locations' }

    # The IANA zone names locations.time_zone is checked against, in order.
    sub time_zones ( $class, $db ) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->query('SELECT name FROM pg_timezone_names ORDER BY name')->arrays->flatten->to_array;
    }

    # List all locations, ordered by name.
    sub list ($class, $db) {
        $db = $db->db if $db isa Registry::DAO;
        my $results = $db->select(
            $class->table,
            '*',
            {},
            { order_by => 'name' }
        )->expand->hashes;

        return [ map { $class->new(%$_) } @$results ];
    }

    sub create ( $class, $db, $data ) {
        _wrap_json_fields($data);
        $data->{slug} //= $class->_free_slug( $db, $data->{name} );
        $class->SUPER::create( $db, $data );
    }

    # The slug of a new location: its name in small letters, "_" for spaces, and a number when a location
    # has that slug already. One that was renamed keeps the slug of its old name.
    sub _free_slug ( $class, $db, $name ) {
        $db = $db->db if $db isa Registry::DAO;
        my $base = lc( $name =~ s/\s+/_/gr );
        my ( $slug, $n ) = ( $base, 1 );
        $slug = $base . '_' . ++$n while $db->select( $class->table, 'id', { slug => $slug } )->rows;
        return $slug;
    }

    # Whether another location has $name. For $location, being edited, that is the name as typed, which
    # the database wants unique. A new location is also refused a name that differs from another only in
    # capitals or in how many spaces it has.
    sub name_taken ( $class, $db, $name, $location = undef ) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->select( $class->table, 'id', { name => $name, id => { '!=' => $location->id } } )->rows > 0
            if $location;
        my $plain = sub ($text) { fc trim($text) =~ s/\s+/ /gr };
        my $wanted = $plain->($name);
        return !!grep { $plain->($_) eq $wanted } $db->select( $class->table, 'name' )->arrays->flatten->each;
    }

    # Holds back everyone else who adds or changes a location until the caller's transaction ends, so
    # that what name_taken says stays true until the location is saved. Reading goes on.
    sub hold_names ( $class, $db ) {
        $db = $db->db if $db isa Registry::DAO;
        $db->query( 'LOCK TABLE ' . $class->table . ' IN SHARE ROW EXCLUSIVE MODE' );
        return;
    }

    method update ($db, $data) {
        _wrap_json_fields($data);
        $self->SUPER::update($db, $data);
    }

    # JSONB columns must be wrapped with { -json => ... } so Mojo::Pg's
    # SQL::Abstract serialises the hash/array rather than trying to
    # interpret it as column-operator-value pairs.
    sub _wrap_json_fields ($data) {
        for my $field (qw(address_info metadata contact_info facilities)) {
            next unless exists $data->{$field};
            if (ref $data->{$field} eq 'HASH' || ref $data->{$field} eq 'ARRAY') {
                $data->{$field} = { -json => $data->{$field} };
            }
        }
    }

    sub validate_address( $class, $addr ) {
        return {} unless $addr;

        my $normalized = ref $addr ? $addr : decode_json($addr);

        die "address_info must be a hashref"
          unless ref $normalized eq 'HASH';

        if ( my $coords = $normalized->{coordinates} ) {
            die "Invalid coordinates structure"
              unless ref $coords eq 'HASH'
              && exists $coords->{lat}
              && exists $coords->{lng};

            die "Invalid latitude"
              unless $coords->{lat} >= -90
              && $coords->{lat} <= 90;

            die "Invalid longitude"
              unless $coords->{lng} >= -180
              && $coords->{lng} <= 180;
        }

        return $normalized;
    }

    method get_formatted_address() {
        return "" unless %$address_info;

        return join(
            "\n",
            $address_info->{street_address} // (),
            ( $address_info->{unit} ? "Unit " . $address_info->{unit} : () ),
            join( ", ",
                grep { defined && length } $address_info->{city},
                $address_info->{state},
                $address_info->{postal_code} ),
            ( $address_info->{country} || "USA" )
        );
    }

    # This address_info on one line, without the parts it lacks: "1 Quay, Unit 4B, Tampa, FL 33601". Empty when it has none.
    sub address_line ( $class, $info ) {
        my ( $street, $unit, $city, $state, $postal_code ) = map { $_ // '' } $info->@{qw( street_address unit city state postal_code )};
        return join ', ', grep {length} $street, length $unit ? "Unit $unit" : '', $city, join ' ', grep {length} $state, $postal_code;
    }

    method has_coordinates() {
        my $coords = $address_info->{coordinates};
        return $coords && exists $coords->{lat} && exists $coords->{lng};
    }

    method get_coordinates() {
        return unless $self->has_coordinates;
        return @{ $address_info->{coordinates} }{qw(lat lng)};
    }

    method address() {
        return $address_info;
    }

    # Legacy field access methods for backward compatibility
    method address_street() {
        return $address_info->{street_address};
    }

    method address_city() {
        return $address_info->{city};
    }

    method address_state() {
        return $address_info->{state};
    }

    method address_zip() {
        return $address_info->{postal_code};
    }

    method description() {
        return $notes;
    }

    method save($db, $data = {}) {
        $db = $db->db if $db isa Registry::DAO;
        # If this has an ID, update; otherwise create
        if ($id) {
            return $self->update($db, $data);
        } else {
            # For new objects, merge instance data with passed data
            my %instance_data = (
                name => $name,
                slug => $slug,
                address_info => $address_info,
                metadata => $metadata,
                notes => $notes,
                time_zone => $time_zone,
            );
            # Remove undefined values
            my %clean_data = map { defined $instance_data{$_} ? ($_ => $instance_data{$_}) : () } keys %instance_data;
            return Registry::DAO::Location->create($db, { %clean_data, %$data });
        }
    }
    
}