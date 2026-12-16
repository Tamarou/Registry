# ABOUTME: DAO over registry.tenant_brands: a tenant's display name, accent colour and logo.
# ABOUTME: Checks every field before one upsert, reads without the logo bytes, and serves them by sha.
use 5.42.0;
use Object::Pad;

class Registry::DAO::TenantBrand {
    use Carp qw(croak);
    use DBD::Pg qw(:pg_types);
    use Digest::SHA qw(sha256_hex);
    use Registry::Brand::Contrast qw(accent_ok dark_variant);
    use Registry::Brand::Svg ();

    field $tenant_id    :param :reader;
    field $display_name :param :reader = undef;
    field $accent_color :param :reader = undef;
    field $logo_type    :param :reader = undef;
    field $logo_sha256  :param :reader = undef;
    field $updated_at   :param :reader = undef;
    field $updated_by   :param :reader = undef;

    # The table's CHECKs, held here too so a bad value dies with a message a form can show.
    use constant MAX_LOGO_BYTES => 262144;
    use constant MAX_NAME_CHARS => 80;

    my %EXTENSION = ( 'image/svg+xml' => 'svg', 'image/png' => 'png', 'image/webp' => 'webp' );
    my %FIELDS    = map { $_ => 1 } qw(display_name accent_color logo logo_type);

    # Every column but logo: the bytes are read only by logo_bytes.
    my $COLUMNS = 'tenant_id, display_name, accent_color, logo_type, logo_sha256, updated_at, updated_by';

    sub _raw ($db) { $db isa Registry::DAO ? $db->db : $db }

    sub for_tenant ( $class, $db, $tenant_id ) {
        my $row = _raw($db)->query( "SELECT $COLUMNS FROM registry.tenant_brands WHERE tenant_id = ?", $tenant_id )->hash;
        return $row ? $class->new( $row->%* ) : undef;
    }

    # What a page renders: each field the tenant has set, or its fallback.
    sub brand ( $class, $db, $tenant_id, $fallback_name ) {
        my $row = $class->for_tenant( $db, $tenant_id );
        return {
            display_name => ( $row ? $row->display_name : undef ) // $fallback_name,
            logo_url     => $row ? $row->logo_url    : undef,
            accent       => $row ? $row->accent_color : undef,
            accent_dark  => $row ? $row->accent_dark  : undef,
        };
    }

    # The URL extension a stored logo type is served under, or '' for a type never stored.
    sub extension_for ( $class, $type ) { $EXTENSION{ $type // '' } // '' }

    # The type a file name's extension names, or undef for any other extension.
    sub type_for_filename ( $class, $filename ) {
        my ($ext) = lc( $filename // '' ) =~ /\.([a-z]+)\z/ or return undef;
        my %type = reverse %EXTENSION;
        return $type{$ext};
    }

    method logo_url () {
        return undef unless defined $logo_sha256;
        return "/brand/logo/$logo_sha256.$EXTENSION{$logo_type}";
    }

    method accent_dark () { defined $accent_color ? dark_variant($accent_color) : undef }

    # Changes the fields $data names and keeps the rest. logo => undef clears the logo;
    # display_name or accent_color => undef (or a blank name) returns that field to its
    # fallback. Every field is checked before the one statement that writes, so a refusal
    # leaves the row as it was.
    sub set ( $class, $db, $tenant_id, $data, $user_id ) {
        croak 'tenant id is required' unless defined $tenant_id;
        my @unknown = grep { !$FIELDS{$_} } sort keys %$data;
        croak "unknown brand field(s): @unknown" if @unknown;
        croak 'logo_type was given without a logo' if exists $data->{logo_type} && !exists $data->{logo};

        # The checks touch nothing but the values, so whatever dies in them is a refusal of a
        # value, thrown as Refused for a form to show; a database error stays a plain die.
        my %set;
        eval {
            if ( exists $data->{display_name} ) {
                my $name = $data->{display_name} // '';
                $name =~ s/\A\s+|\s+\z//g;
                croak 'display name contains control characters' if $name =~ /\p{Cc}/;
                croak 'display name is longer than ' . MAX_NAME_CHARS . ' characters' if length $name > MAX_NAME_CHARS;
                $set{display_name} = length $name ? $name : undef;
            }
            if ( exists $data->{accent_color} ) {
                $set{accent_color} = defined $data->{accent_color} ? accent_ok( lc $data->{accent_color} )->{accent} : undef;
            }
            if ( exists $data->{logo} ) {
                my ( $bytes, $type ) = defined $data->{logo} ? _checked_logo( $data->{logo}, $data->{logo_type} ) : ();
                $set{logo}        = $bytes;
                $set{logo_type}   = $type;
                $set{logo_sha256} = defined $bytes ? sha256_hex($bytes) : undef;
            }
            1;
        } or Registry::DAO::TenantBrand::Refused->throw( $@ =~ s/ at \S+ line \d+\.?\s*\z//r . "\n" );

        my @cols = sort keys %set;
        my @values = map { $_ eq 'logo' ? { type => PG_BYTEA, value => $set{$_} } : $set{$_} } @cols;
        my $insert = join ', ', 'tenant_id', @cols, 'updated_by';
        my $marks  = join ', ', ('?') x ( @cols + 2 );
        my $update = join ', ', ( map {"$_ = EXCLUDED.$_"} @cols ), 'updated_at = now()', 'updated_by = EXCLUDED.updated_by';

        my $row = _raw($db)->query( qq{
            INSERT INTO registry.tenant_brands ($insert) VALUES ($marks)
            ON CONFLICT (tenant_id) DO UPDATE SET $update
            RETURNING $COLUMNS
        }, $tenant_id, @values, $user_id )->hash;
        return $class->new( $row->%* );
    }

    # { bytes, type } for the tenant's current logo when $sha is its sha, else undef.
    sub logo_bytes ( $class, $db, $tenant_id, $sha ) {
        return undef unless defined $sha && $sha =~ /\A[0-9a-f]{64}\z/;
        my $row = _raw($db)->query( q{
            SELECT logo, logo_type FROM registry.tenant_brands
             WHERE tenant_id = ? AND logo_sha256 = ?
        }, $tenant_id, $sha )->hash;
        return $row ? { bytes => $row->{logo}, type => $row->{logo_type} } : undef;
    }

    # The bytes to store and their type, or dies. A type is trusted only when the bytes
    # have its shape; an SVG is stored as the allowlist re-serialised it.
    sub _checked_logo ( $bytes, $type ) {
        utf8::downgrade( $bytes, 1 ) or croak 'logo must be bytes, not characters';
        croak 'logo is empty' unless length $bytes;
        croak 'logo is larger than ' . MAX_LOGO_BYTES . ' bytes' if length $bytes > MAX_LOGO_BYTES;
        croak 'logo type ' . ( defined $type ? "'$type'" : 'undef' ) . ' is not SVG, PNG or WebP'
            unless defined $type && $EXTENSION{$type};

        if ( $type eq 'image/png' ) {
            croak 'logo is not a PNG' unless _is_png($bytes);
        }
        elsif ( $type eq 'image/webp' ) {
            croak 'logo is not a WebP' unless _is_webp($bytes);
        }
        else {
            $bytes = Registry::Brand::Svg::clean($bytes);
            croak 'logo is larger than ' . MAX_LOGO_BYTES . ' bytes once cleaned' if length $bytes > MAX_LOGO_BYTES;
        }
        return ( $bytes, $type );
    }

    # The signature, IHDR first, then whole chunks ending at IEND on the last byte, so nothing
    # can follow the image.
    sub _is_png ($bytes) {
        return 0 unless substr( $bytes, 0, 8 ) eq "\x89PNG\r\n\x1a\n";
        my ( $pos, $len ) = ( 8, length $bytes );
        my $first = 1;
        while ( $pos + 12 <= $len ) {
            my ( $size, $chunk ) = unpack 'N a4', substr( $bytes, $pos, 8 );
            return 0 unless $chunk =~ /\A[A-Za-z]{4}\z/ && $size < 2**31;
            return 0 if $first && !( $chunk eq 'IHDR' && $size == 13 );
            $first = 0;
            $pos += 12 + $size;
            return 0 if $pos > $len;
            return $pos == $len && $size == 0 if $chunk eq 'IEND';
        }
        return 0;
    }

    # RIFF whose declared size is the file's, WEBP, then whole chunks to the last byte.
    sub _is_webp ($bytes) {
        my $len = length $bytes;
        return 0 unless $len >= 20 && substr( $bytes, 0, 4 ) eq 'RIFF' && substr( $bytes, 8, 4 ) eq 'WEBP';
        return 0 unless unpack( 'V', substr( $bytes, 4, 4 ) ) + 8 == $len;
        return 0 unless substr( $bytes, 12, 4 ) =~ /\AVP8[ LX]\z/;
        my $pos = 12;
        while ( $pos + 8 <= $len ) {
            my ( $chunk, $size ) = unpack 'a4 V', substr( $bytes, $pos, 8 );
            return 0 unless $chunk =~ /\A[A-Z0-9 ]{4}\z/;
            $pos += 8 + $size + ( $size & 1 );
        }
        return $pos == $len;
    }
}

# What set refuses a value with: a message for the form that sent it, never a database error.
package Registry::DAO::TenantBrand::Refused { use Mojo::Base 'Mojo::Exception' }

1;
