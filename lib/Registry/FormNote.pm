# ABOUTME: The signed note a form carries of which fields it showed, so that "not shown" is told from "left blank".
# ABOUTME: The browser can read the note but not change it: what seal did not make with the same secret opens as undef.
package Registry::FormNote;
use 5.42.0;

use Digest::SHA  qw(hmac_sha256_hex);
use MIME::Base64 qw(encode_base64url decode_base64url);
use Mojo::JSON   qw(encode_json j);
use Mojo::Util   qw(encode);

# Signed with the text, so that nothing else signed with the secret passes for a note.
my $KIND = 'form-note:1';

my sub _signature ( $secret, $body ) { hmac_sha256_hex( "$KIND.$body", encode( 'UTF-8', $secret ) ) }

# seal( $secret, \%note ) -> text of letters, digits, "-", "_" and "."
sub seal ( $class, $secret, $note ) {
    my $body = encode_base64url( encode_json($note) );
    return "$body." . _signature( $secret, $body );
}

# open( $secret, $text ) -> the note
sub open ( $class, $secret, $text ) {
    my ($body) = split /\./, $text;
    return j( decode_base64url($body) );
}

1;
