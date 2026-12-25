# ABOUTME: The signed note a form carries of which fields it showed, so that "not shown" is told from "left blank".
# ABOUTME: The browser can read the note but not change it: what seal did not make with the same secret opens as undef.
package Registry::FormNote;
use 5.42.0;

use Digest::SHA  qw(hmac_sha256_hex);
use MIME::Base64 qw(encode_base64url decode_base64url);
use Mojo::JSON   qw(encode_json j);
use Mojo::Util   qw(encode secure_compare);

# Signed with the text, so that nothing else signed with the secret passes for a note.
my $KIND = 'form-note:1';

# The longest text opened. A form of 100 fields of 64 characters needs half of this.
my $MAX_LENGTH = 20_000;

my sub _signature ( $secret, $body ) { hmac_sha256_hex( "$KIND.$body", encode( 'UTF-8', $secret ) ) }

# seal( $secret, \%note ) -> text of letters, digits, "-", "_" and "."
sub seal ( $class, $secret, $note ) {
    my $body = encode_base64url( encode_json($note) );
    return "$body." . _signature( $secret, $body );
}

# open( $secret, $text ) -> the note, or undef for any text that seal did not make with this secret
#
# Never dies and never warns. The text comes from a browser, so nothing in it
# is decoded before its signature holds.
sub open ( $class, $secret, $text ) {
    return undef if !defined $text || ref $text || length $text > $MAX_LENGTH;
    my ( $body, $signature ) = $text =~ /\A([A-Za-z0-9_-]+)\.([0-9a-f]{64})\z/ or return undef;
    return undef unless secure_compare( $signature, _signature( $secret, $body ) );
    return j( decode_base64url($body) );
}

1;
