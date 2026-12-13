# ABOUTME: DAO for WebAuthn passkey credentials. Handles CRUD operations,
# ABOUTME: sign count tracking with replay protection, and per-user queries.
use 5.42.0;
use Object::Pad;

class Registry::DAO::Passkey :isa(Registry::DAO::Object) {
    use Carp qw(croak);
    use Scalar::Util qw(blessed);

    field $id :param :reader;
    field $user_id :param :reader;
    field $credential_id :param :reader;
    field $public_key :param :reader;
    field $sign_count :param :reader = 0;
    field $device_name :param :reader = undef;
    field $created_at :param :reader = undef;
    field $last_used_at :param :reader = undef;

    sub table { 'passkeys' }

    # Credential ids and keys are arbitrary bytes. Bound as text, a NUL ends them
    # and a high byte is stored UTF-8 encoded, so they are bound as bytea.
    my @BYTES = qw( credential_id public_key );
    sub _bytea ($value) { \[ '?', { type => DBD::Pg::PG_BYTEA(), value => $value } ] }

    sub create ( $class, $db, $data ) {
        my %data = %$data;
        $data{$_} = _bytea( $data{$_} ) for grep { defined $data{$_} && !ref $data{$_} } @BYTES;
        return $class->SUPER::create( $db, \%data );
    }

    sub find ( $class, $db, $filter = {}, @rest ) {
        my %filter = %$filter;
        for ( grep { defined $filter{$_} && !ref $filter{$_} } @BYTES ) {
            my $bytes = _bytea( $filter{$_} );
            $filter{$_} = \[ '= ?', $$bytes->[1] ];
        }
        return $class->SUPER::find( $db, \%filter, @rest );
    }

    method update_sign_count ($db, $new_count) {
        # Only check for regression when stored count is non-zero.
        # Some authenticators always report sign_count=0 and never increment.
        croak "Sign count regression detected (replay attack?): stored=$sign_count, received=$new_count"
            if $sign_count > 0 && $new_count <= $sign_count;

        $db = $db->db if $db isa Registry::DAO;

        # Atomic conditional UPDATE prevents concurrent replay.
        # Allow update when: sign_count=0 (authenticator doesn't track) OR sign_count < new.
        my $result = $db->query(
            'UPDATE passkeys SET sign_count = $1, last_used_at = now()
             WHERE id = $2 AND (sign_count = 0 OR sign_count < $1)
             RETURNING *',
            $new_count, $id
        )->expand->hash;

        croak "Sign count update failed (concurrent replay?)" unless $result;

        return blessed($self)->new($result->%*);
    }

    sub for_user ($class, $db, $user_id) {
        $db = $db->db if $db isa Registry::DAO;

        my @rows = $db->select('passkeys', '*', { user_id => $user_id },
            { -asc => 'created_at' })->hashes->each;

        return map { $class->new(%$_) } @rows;
    }
}

1;
