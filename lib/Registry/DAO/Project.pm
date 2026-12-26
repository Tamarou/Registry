use 5.42.0;
use Object::Pad;

class Registry::DAO::Project :isa(Registry::DAO::Object) {
    use Mojo::JSON qw(from_json encode_json);
    use Carp qw(croak);


    field $id :param :reader;
    field $name :param :reader;
    field $slug :param :reader;
    field $program_type_slug :param :reader;
    field $metadata :param :reader = {};
    field $notes :param :reader = '';
    field $status :param :reader = 'draft';
    field $seats_per_occurrence :param :reader = undef;    # a class's default seats per occurrence
    field $created_at :param :reader;
    field $updated_at :param :reader;

    sub table { 'projects' }

    # Description alias for the notes field, used by workflow steps that
    # expect a description accessor (e.g. SelectProgram).
    method description { $notes }

    # List all projects, ordered by name.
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

    ADJUST {
        # Decode JSON metadata if it's a string. PostgreSQL gives characters, and
        # decode_json takes bytes: it dies of an accent or a curly quote.
        if (defined $metadata && !ref $metadata) {
            try {
                $metadata = from_json($metadata);
            }
            catch ($e) {
                croak "Failed to decode project metadata: $e";
            }
        }
    }

    sub create ( $class, $db, $data ) {
        $data->{slug} //= lc( $data->{name} =~ s/\s+/_/gr ) if defined $data->{name};
        
        # Encode metadata as JSON if it's a hashref
        if (exists $data->{metadata} && ref $data->{metadata} eq 'HASH') {
            $data->{metadata} = { -json => $data->{metadata} };
        }
        
        $class->SUPER::create( $db, $data );
    }

    method update ($db, $data) {
        # Encode metadata as JSON if it's a hashref
        if (exists $data->{metadata} && ref $data->{metadata} eq 'HASH') {
            $data->{metadata} = { -json => $data->{metadata} };
        }
        
        $self->SUPER::update($db, $data);
    }

}