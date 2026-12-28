#!/usr/bin/env perl
# ABOUTME: Tests /admin/brand: a tenant admin saves display name, accent and logo; anyone else changes nothing,
# ABOUTME: and every refusal (accent, upload type, size, CSRF) re-renders or answers without storing a byte.
use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use Test::More;
use Test::Mojo;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as join_tenant );
use Test::Registry::Connector qw( connector_tenant );
use Registry::DAO::TenantBrand;
use Registry::DAO::User;

local $ENV{REGISTRY_BASE_DOMAINS}        = 'localhost';
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;

my $A = connector_tenant( $dao, 'branda' );
my $B = connector_tenant( $dao, 'brandb' );
my %HA = ( Host => 'branda.localhost' );
my %HB = ( Host => 'brandb.localhost' );

my $student = Registry::DAO::User->create( $db, {
    username => 'branda_student', name => 'Student', user_type => 'student', email => 'branda_student@connector.test',
} );
join_tenant( $db, $student, 'student', 'branda' );

sub png_chunk ( $type, $data ) { pack( 'N', length $data ) . $type . $data . "\0\0\0\0" }

# A PNG of exactly $size bytes: the IDAT is padded to make up the rest.
sub png_of ($size) {
    my $head = "\x89PNG\r\n\x1a\n" . png_chunk( 'IHDR', pack( 'NNCCCCC', 1, 1, 8, 6, 0, 0, 0 ) );
    my $tail = png_chunk( 'IEND', '' );
    return $head . png_chunk( 'IDAT', "\0" x ( $size - length($head) - length($tail) - 12 ) ) . $tail;
}
my $PNG = png_of(200);
my $SVG = q{<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><rect width="10" height="10" fill="#bf349a"/></svg>};

sub upload ( $bytes, $filename, $type ) { { content => $bytes, filename => $filename, 'Content-Type' => $type } }

# A signed-in client for $user; Test::Registry::Mojo adds the CSRF token to every POST.
sub as ($user) {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    authenticate_as( $t, $user ) if $user;
    return $t;
}

# The stored row as plain data, with the logo's bytes, so before and after compare exactly.
sub row_of ($tenant) {
    my $row = Registry::DAO::TenantBrand->for_tenant( $db, $tenant->id ) or return undef;
    my $logo = $row->logo_sha256 ? $tenant->logo_bytes( $db, $row->logo_sha256 ) : undef;
    return {
        display_name => $row->display_name, accent_color => $row->accent_color,
        logo_sha256  => $row->logo_sha256,  logo_type    => $row->logo_type,
        logo         => $logo && $logo->{bytes}, updated_at => $row->updated_at,
    };
}

# Sets tenant $who's brand to a known state through the DAO, so each subtest starts from it.
sub known_brand ( $who = $A ) {
    $who->{tenant}->set_brand( $db, {
        display_name => 'Known Name', accent_color => '#8c2771', logo => $SVG, logo_type => 'image/svg+xml',
    }, $who->{admin}->id );
    return row_of( $who->{tenant} );
}

subtest 'admin sees the form; staff are refused' => sub {
    known_brand();
    as( $A->{admin} )->get_ok( '/admin/brand' => \%HA )->status_is(200)
      ->element_exists('form[action="/admin/brand"][method="post"][enctype="multipart/form-data"]')
      ->element_exists('input[name="display_name"][value="Known Name"]')
      ->element_exists('input[name="accent_color"][value="#8c2771"]')
      ->element_exists('input[type="file"][name="logo"]')
      ->element_exists('.brand-preview .btn.btn-primary')
      ->element_exists('.brand-preview a')
      ->content_like(qr/\.brand-preview\s*\{[^}]*--color-primary:\s*#8c2771/)
      ->content_like(qr/\[data-theme="dark"\]\s*\.brand-preview\s*\{[^}]*--color-link:\s*#[0-9a-f]{6}/);
    as( $A->{staff} )->get_ok( '/admin/brand' => \%HA )->status_is(403);
};

subtest 'admin saves display name, accent and logo' => sub {
    my $t = as( $A->{admin} );
    $t->post_ok( '/admin/brand' => \%HA => form => {
        display_name => 'Audit Arts', accent_color => '#BF349A', logo => upload( $PNG, 'logo.png', 'image/png' ),
    } )->status_is(302)->header_is( Location => '/admin/brand' );
    my $row = row_of( $A->{tenant} );
    is $row->{display_name}, 'Audit Arts', 'display name saved';
    is $row->{accent_color}, '#bf349a',    'accent saved';
    is $row->{logo_type},    'image/png',  'logo type saved';
    is $row->{logo},         $PNG,         'logo bytes saved';

    $t->get_ok( '/admin/brand' => \%HA )->status_is(200)->content_like(qr/saved/i)
      ->element_exists(qq{img[src="/brand/logo/$row->{logo_sha256}.png"][alt="Audit Arts"]});

    $t->post_ok( '/admin/brand' => \%HA => form => {
        display_name => 'Audit Arts', accent_color => '#bf349a', logo => upload( $SVG, 'mark.svg', 'image/svg+xml' ),
    } )->status_is(302);
    is row_of( $A->{tenant} )->{logo_type}, 'image/svg+xml', 'an SVG logo replaces the PNG';

    $t->post_ok( '/admin/brand' => \%HA => form => { display_name => 'Audit Arts', accent_color => '#bf349a', remove_logo => 1 } )
      ->status_is(302);
    is row_of( $A->{tenant} )->{logo_sha256}, undef, 'remove_logo clears the logo';
};

subtest 'non-admin posts change nothing' => sub {
    my $before = known_brand();
    my %post = ( display_name => 'Hijacked', accent_color => '#000000', logo => upload( $PNG, 'x.png', 'image/png' ) );
    for my $who (qw( staff parent )) {
        as( $A->{$who} )->post_ok( '/admin/brand' => \%HA => form => {%post} )->status_is( 403, "$who: 403" );
    }
    as($student)->post_ok( '/admin/brand' => \%HA => form => {%post} )->status_is( 403, 'student: 403' );
    as(undef)->post_ok( '/admin/brand' => \%HA => form => {%post} )->status_is( 302, 'anonymous: redirected' )
      ->header_like( Location => qr{/auth/login} );
    is_deeply row_of( $A->{tenant} ), $before, 'the stored brand is unchanged';
};

subtest 'post without csrf is refused' => sub {
    my $before = known_brand();
    my $t = as( $A->{admin} );
    $t->get_ok( '/admin/brand' => \%HA )->status_is(200);
    # Test::Mojo's own post_ok sends the form exactly as given: no token.
    Test::Mojo::post_ok( $t, '/admin/brand' => \%HA => form => { display_name => 'No Token', accent_color => '#000000' } )
      ->status_is(403);
    Test::Mojo::post_ok( $t, '/admin/brand' => \%HA => form => { csrf_token => 'forged', display_name => 'No Token' } )
      ->status_is(403);
    is_deeply row_of( $A->{tenant} ), $before, 'nothing saved';
};

subtest 'oversized uploads are refused cleanly' => sub {
    known_brand();
    my $t = as( $A->{admin} );
    my $max = Registry::DAO::TenantBrand::MAX_LOGO_BYTES;
    $t->post_ok( '/admin/brand' => \%HA => form => {
        display_name => 'Known Name', accent_color => '#8c2771', logo => upload( png_of($max), 'max.png', 'image/png' ),
    } )->status_is( 302, 'a 256KB file saves' );
    is length row_of( $A->{tenant} )->{logo}, $max, 'all 256KB stored';

    my $before = row_of( $A->{tenant} );
    $t->post_ok( '/admin/brand' => \%HA => form => {
        display_name => 'Too Big', accent_color => '#8c2771', logo => upload( png_of( 300 * 1024 ), 'big.png', 'image/png' ),
    } )->status_is( 400, 'a 300KB file is refused' )
      ->element_exists('form[action="/admin/brand"]')->text_like( '.alert-error p' => qr/larger than $max bytes/ );
    is_deeply row_of( $A->{tenant} ), $before, 'nothing stored from the 300KB post';

    my $huge = Test::Registry::Mojo->new('Registry');
    $huge->ua->max_redirects(0);
    authenticate_as( $huge, $A->{admin} );
    $huge->post_ok( '/admin/brand' => \%HA => form => {
        display_name => 'Huge', logo => upload( 'x' x ( 20 * 1024 * 1024 ), 'huge.png', 'image/png' ),
    } );
    my $code = $huge->tx->res->code;
    is $code, 413, "a 20MB upload answers 413, not a 500";
    $huge->text_like( ".alert-error p" => qr/larger than the server accepts/ );
    is_deeply row_of( $A->{tenant} ), $before, 'nothing stored from the 20MB post';
};

subtest 'mistyped uploads are refused' => sub {
    my $before = known_brand();
    my $t = as( $A->{admin} );
    my $HTML = '<!doctype html><html><body><script>alert(1)</script></body></html>';
    my @cases = (
        [ 'SVG named .png',                    upload( $SVG,  'logo.png', 'image/png' ),    qr/not a PNG/ ],
        [ 'HTML named .png',                   upload( $HTML, 'logo.png', 'image/png' ),    qr/not a PNG/ ],
        [ 'part declared image/png holds SVG', upload( $SVG,  'logo.svg', 'image/png' ),    qr/image\/png/ ],
        [ 'a GIF',            upload( "GIF89a\x01\0\x01\0\0\0\0;", 'logo.gif', 'image/gif' ), qr/SVG, PNG or WebP/ ],
        [ 'SVG with <script>',
          upload( q{<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>}, 'logo.svg', 'image/svg+xml' ),
          qr/element <script>/ ],
    );
    for my $case (@cases) {
        my ( $what, $file, $reason ) = @$case;
        $t->post_ok( '/admin/brand' => \%HA => form => { display_name => 'Known Name', accent_color => '#8c2771', logo => $file } )
          ->status_is( 400, "$what: 400" )->text_like( '.alert-error p' => $reason, "$what: the reason" );
        is_deeply row_of( $A->{tenant} ), $before, "$what: previous logo kept";
    }
};

subtest 'refused accent saves nothing' => sub {
    my $before = known_brand();
    my $t = as( $A->{admin} );
    $t->post_ok( '/admin/brand' => \%HA => form => {
        display_name => 'Typed Name', accent_color => '#ffff00', logo => upload( $PNG, 'logo.png', 'image/png' ),
    } )->status_is(400)
      ->text_like( '.alert-error p' => qr/accent #ffff00 reaches only/, "the DAO's message" )
      ->element_exists( 'input[name="display_name"][value="Typed Name"]', 'the typed display name is kept' )
      ->element_exists( 'input[name="accent_color"][value="#ffff00"]',    'the typed accent is kept' );
    is_deeply row_of( $A->{tenant} ), $before, 'display name, accent and logo unchanged';
};

subtest 'css injection accent refused' => sub {
    my $before = known_brand();
    my $t = as( $A->{admin} );
    for my $accent ( '#fff;}body{display:none', 'red', 'url(https://evil.test/x)', '#8c2771</style><script>x</script>' ) {
        $t->post_ok( '/admin/brand' => \%HA => form => { display_name => 'Known Name', accent_color => $accent } )
          ->status_is( 400, "$accent: 400" );
        my $styles = join "\n", $t->tx->res->dom->find('style')->map('text')->each;
        unlike $styles, qr/display:none|evil\.test|\bred\b/, "$accent: not in the re-rendered page's <style>";
        unlike $t->tx->res->body, qr/<script>x<\/script>/, "$accent: never unescaped in the page";
        for my $page ( '/admin/brand', '/' ) {
            $t->get_ok( $page => \%HA );
            my $css = join "\n", $t->tx->res->dom->find('style')->map('text')->each;
            unlike $css, qr/display:none|evil\.test|\bred\b/, "$accent: not in $page\'s <style>";
        }
    }
    is_deeply row_of( $A->{tenant} ), $before, 'nothing saved';
};

subtest 'display name is escaped' => sub {
    my $name = '<script>alert("x")</script>';
    my $t = as( $A->{admin} );
    $t->post_ok( '/admin/brand' => \%HA => form => { display_name => $name, accent_color => '#8c2771' } )->status_is(302);
    is row_of( $A->{tenant} )->{display_name}, $name, 'stored as typed text';
    $t->get_ok( '/admin/brand' => \%HA )->status_is(200)
      ->element_exists( qq{input[name="display_name"][value='$name']}, 'the form holds it as a value' );
    unlike $t->tx->res->body, qr/<script>alert\("x"\)/, 'never unescaped anywhere in the page, layout included';
    like $t->tx->res->body, qr/&lt;script&gt;alert/, 'rendered as escaped text';
};

subtest 'admin of another tenant cannot save' => sub {
    my $before = known_brand($B);
    my $t = as( $A->{admin} );
    $t->get_ok( '/admin/brand' => \%HB );
    ok $t->tx->res->code == 403 || $t->tx->res->code == 302, 'GET on B: 403 or sign-in';
    # The 403 page carries B's public brand in its bar, as any page on B's host does; not B's form.
    $t->element_exists_not( 'main form, input[name="display_name"]', "B's brand form is not shown" );
    $t->post_ok( '/admin/brand' => \%HB => form => { display_name => 'From A', accent_color => '#000000' } );
    ok $t->tx->res->code == 403 || $t->tx->res->code == 302, 'POST on B: 403 or sign-in';
    is_deeply row_of( $B->{tenant} ), $before, "B's row is unchanged";
};

subtest 'an internal error is not shown as a form error' => sub {
    my $before = known_brand();
    my $t = as( $A->{admin} );
    $t->post_ok( '/admin/brand' => \%HA => form => { display_name => 'x' x 81 } )->status_is( 400, 'a refusal is a 400' )
      ->text_like( '.alert-error p' => qr/display name is longer than 80 characters/, "the DAO's message" )
      ->text_unlike( '.alert-error p' => qr/ at \S+ line \d+/, 'without the file and line' );

    # A rule the database holds and the DAO does not check: breaking it is a database error, not a refusal.
    $db->query(q{ALTER TABLE registry.tenant_brands ADD CONSTRAINT internal_error_probe CHECK (display_name <> 'Probe Name')});
    $t->post_ok( '/admin/brand' => \%HA => form => { display_name => 'Probe Name' } )->status_is( 500, 'a database error is a 500' )
      ->element_exists_not( '.alert-error', 'not shown as a form error' )
      ->element_exists_not( 'form[action="/admin/brand"]', 'the form is not re-rendered' );
    $db->query('ALTER TABLE registry.tenant_brands DROP CONSTRAINT internal_error_probe');
    is_deeply row_of( $A->{tenant} ), $before, 'nothing saved';
};

subtest 'empty post changes nothing' => sub {
    my $before = known_brand();
    my $t = as( $A->{admin} );
    $t->post_ok( '/admin/brand' => \%HA )->status_isnt(500);
    ok $t->tx->res->code < 500, 'no server error';
    is_deeply row_of( $A->{tenant} ), $before, 'nothing cleared';
};

done_testing;
