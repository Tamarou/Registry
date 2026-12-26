# ABOUTME: The signed note a form carries of which fields it showed, so that "not shown" is told from "left blank".
# ABOUTME: The browser can read the note but not change it: what seal did not make with the same secret opens as undef.
package Registry::FormNote;
use 5.42.0;

use Carp         qw(croak);
use Digest::SHA  qw(hmac_sha256_hex);
use MIME::Base64 qw(encode_base64url decode_base64url);
use Mojo::JSON   qw(encode_json j);
use Mojo::Util   qw(encode secure_compare);

# Signed with the text, so that nothing else signed with the secret passes for a note.
my $KIND = 'form-note:1';

# The longest text opened. A form of 100 fields of 64 characters needs half of this.
my $MAX_LENGTH = 20_000;

# What a note holds. revision alone may be missing or undef: there is none until tenants have their own pages.
my @REQUIRED = qw(run page form fields version);
my %KNOWN    = map { $_ => 1 } @REQUIRED, 'revision';

my sub _is_filled ($value) { defined $value && !ref $value && length $value }

# What is wrong with this note, or undef when it is whole.
my sub _fault ($note) {
    return 'a note is a hash' unless ref $note eq 'HASH';
    for my $key ( sort keys %$note ) {
        return "a note has no '$key'" unless $KNOWN{$key};
    }
    for my $key (@REQUIRED) {
        return "a note needs '$key'" unless length( $note->{$key} // '' );
    }
    return "'fields' in a note is a list of ids"
        unless ref $note->{fields} eq 'ARRAY' && !grep { !_is_filled($_) } $note->{fields}->@*;
    for my $key ( grep { $_ ne 'fields' } keys %KNOWN ) {
        return "'$key' in a note is plain text or a number" if ref $note->{$key};
    }
    return undef;
}

# With a blank secret anyone could sign. A list is the app's secrets, passed whole by mistake.
my sub _is_secret ($secret) { _is_filled($secret) && $secret =~ /\S/ }

my sub _signature ( $secret, $body ) { hmac_sha256_hex( "$KIND.$body", encode( 'UTF-8', $secret ) ) }

# seal( $secret, \%note ) -> text of letters, digits, "-", "_" and "."
#
# Dies when the secret is blank or open would not give the note back: either is a fault in our code.
sub seal ( $class, $secret, $note ) {
    croak 'A note needs a secret to be signed with' unless _is_secret($secret);
    if ( my $fault = _fault($note) ) { croak "Cannot seal: $fault" }

    my $body = encode_base64url( encode_json($note) );
    my $text = "$body." . _signature( $secret, $body );
    croak "Cannot seal: a note of @{[ length $text ]} characters is too long" if length $text > $MAX_LENGTH;
    return $text;
}

# open( $secret, $text ) -> the note, or undef for any text that seal did not make with this secret
#
# Never dies and never warns. The text comes from a browser, so nothing in it
# is decoded before its signature holds.
sub open ( $class, $secret, $text ) {
    return undef unless _is_secret($secret) && _is_filled($text) && length $text <= $MAX_LENGTH;
    my ( $body, $signature ) = $text =~ /\A([A-Za-z0-9_-]+)\.([0-9a-f]{64})\z/ or return undef;
    return undef unless secure_compare( $signature, _signature( $secret, $body ) );

    # Another release may have sealed it, with other keys.
    my $note = j( decode_base64url($body) );
    return _fault($note) ? undef : $note;
}

1;
