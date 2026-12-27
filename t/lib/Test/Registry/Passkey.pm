# ABOUTME: A software authenticator for tests: a P-256 key that answers WebAuthn registration and sign-in options.
# ABOUTME: It encodes what a browser posts, with "none" attestation and DER signatures, as real authenticators do.
package Test::Registry::Passkey;
use 5.42.0;
use warnings;

use CBOR::XS     qw(encode_cbor);
use Crypt::PK::ECC;
use Digest::SHA  qw(sha256);
use Mojo::JSON   qw(encode_json);
use MIME::Base64 qw(encode_base64url);

sub new ( $class, %args ) {
    my $pk = Crypt::PK::ECC->new;
    $pk->generate_key('secp256r1');
    return bless {
        origin => $args{origin},
        rp_id  => $args{rp_id},
        pk     => $pk,
        id     => join( '', map { chr int rand 256 } 1 .. 32 ),
        count  => 0,
        # The user-verified flag: off for a device that was only touched.
        verified => ( $args{verifies_user} // 1 ) ? 0x04 : 0,
    }, $class;
}

sub _client_data ( $self, $type, $options ) {
    return encode_json( { type => $type, challenge => $options->{challenge}, origin => $self->{origin} } );
}

sub _flags_and_count ( $self, $flags ) {
    return sha256( $self->{rp_id} ) . pack( 'C', $flags ) . pack( 'N', $self->{count} );
}

# What navigator.credentials.create posts back for $options from register/begin.
sub attestation ( $self, $options ) {
    my $raw  = $self->{pk}->export_key_raw('public');    # 0x04 || x || y
    my $cose = encode_cbor( { 1 => 2, 3 => -7, -1 => 1, -2 => substr( $raw, 1, 32 ), -3 => substr( $raw, 33, 32 ) } );
    # User present, attested credential data included, and user verified when it does that.
    my $auth_data = $self->_flags_and_count( 0x41 | $self->{verified} ) . ( "\0" x 16 ) . pack( 'n', length $self->{id} ) . $self->{id} . $cose;
    my $id = encode_base64url( $self->{id} );
    return {
        id => $id, rawId => $id, type => 'public-key',
        response => {
            clientDataJSON    => encode_base64url( $self->_client_data( 'webauthn.create', $options ) ),
            attestationObject => encode_base64url( encode_cbor( { fmt => 'none', attStmt => {}, authData => $auth_data } ) ),
        },
    };
}

# What navigator.credentials.get posts back for $options from auth/begin.
sub assertion ( $self, $options ) {
    $self->{count}++;
    my $client_data = $self->_client_data( 'webauthn.get', $options );
    my $auth_data   = $self->_flags_and_count( 0x01 | $self->{verified} );
    my $id          = encode_base64url( $self->{id} );
    return {
        id => $id, rawId => $id, type => 'public-key',
        response => {
            clientDataJSON    => encode_base64url($client_data),
            authenticatorData => encode_base64url($auth_data),
            signature         => encode_base64url( $self->{pk}->sign_message( $auth_data . sha256($client_data), 'SHA256' ) ),
        },
    };
}

1;
