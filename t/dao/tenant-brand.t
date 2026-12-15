#!/usr/bin/env perl
# ABOUTME: A tenant's brand through Tenant->brand, set_brand and logo_bytes: reads, writes, per-field
# ABOUTME: fallback, the accent rule, logo checks by magic bytes and size, atomicity and tenant isolation.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use POSIX ();
use Digest::SHA qw(sha256_hex);

use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Fork qw( forget_inherited_handles reap );
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::Brand::Contrast qw(dark_variant);

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

my $admin = Test::Registry::Fixtures::create_user( $dao,
    { username => 'brand_admin', name => 'Brand Admin', email => 'brand_admin@test.local', user_type => 'admin' } );

my $n = 0;
sub fresh_tenant () {
    $n++;
    return Test::Registry::Fixtures::create_tenant( $dao, { name => "Brand Arts $n", slug => "brand_arts_$n" } );
}

sub row ($tenant) {
    $db->query( 'SELECT * FROM registry.tenant_brands WHERE tenant_id = ?', $tenant->id )->hash;
}

# Byte strings shaped like each format: enough structure to pass a magic-byte and chunk check.
sub png_chunk ( $type, $data ) { pack( 'N', length $data ) . $type . $data . "\0\0\0\0" }

sub png ( $total = undef ) {
    my $sig  = "\x89PNG\r\n\x1a\n";
    my $ihdr = png_chunk( 'IHDR', pack( 'NNCCCCC', 1, 1, 8, 6, 0, 0, 0 ) );
    my $iend = png_chunk( 'IEND', '' );
    my $fill = defined $total ? $total - length($sig) - length($ihdr) - length($iend) - 12 : 10;
    return $sig . $ihdr . png_chunk( 'IDAT', "\0" x $fill ) . $iend;
}

sub webp () {
    my $body = 'WEBP' . 'VP8L' . pack( 'V', 6 ) . "\x2f\0\0\0\0\0";
    return 'RIFF' . pack( 'V', length $body ) . $body;
}

my $SVG = q{<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><rect width="10" height="10" fill="#bf349a"/></svg>};

subtest 'with no row, brand is the tenant name and nothing else' => sub {
    my $tenant = fresh_tenant();
    is_deeply $tenant->brand($db),
        { display_name => $tenant->name, logo_url => undef, accent => undef, accent_dark => undef },
        'the defaults';
};

subtest 'a failing accent dies naming the surface and the ratio' => sub {
    my $tenant = fresh_tenant();
    eval { $tenant->set_brand( $db, { accent_color => '#f7e8f2' }, $admin->id ) };
    like $@, qr/light card/, 'names the surface';
    like $@, qr/\d+\.\d\d:1/, 'names the ratio';
    isa_ok $@, 'Registry::DAO::TenantBrand::Refused', 'the refusal';
    ok !row($tenant), 'nothing stored';
};

subtest 'a passing accent is stored and read back with its dark variant' => sub {
    my $tenant = fresh_tenant();
    $tenant->set_brand( $db, { accent_color => '#bf349a' }, $admin->id );
    is row($tenant)->{accent_color}, '#bf349a', 'stored';
    is row($tenant)->{updated_by}, $admin->id, 'who saved it';
    my $brand = $tenant->brand($db);
    is $brand->{accent},      '#bf349a',               'accent';
    is $brand->{accent_dark}, dark_variant('#bf349a'), 'dark variant, computed on read';
};

subtest 'uppercase accent never hits the CHECK' => sub {
    my $tenant = fresh_tenant();
    my $ok = eval { $tenant->set_brand( $db, { accent_color => '#BF349A' }, $admin->id ); 1 };
    ok $ok, 'saved without a database error' or diag $@;
    is row($tenant)->{accent_color}, '#bf349a', 'normalised to lowercase';
};

subtest 'an SVG logo is stored cleaned, with its sha and a .svg URL' => sub {
    my $tenant = fresh_tenant();
    my $dirty  = qq{<?xml version="1.0" encoding="UTF-8"?>\n<!-- a comment -->\n$SVG};
    $tenant->set_brand( $db, { logo => $dirty, logo_type => 'image/svg+xml' }, $admin->id );
    my $r = row($tenant);
    my $clean = Registry::Brand::Svg::clean($dirty);
    is $r->{logo},        $clean,             'the cleaned bytes';
    is $r->{logo_type},   'image/svg+xml',    'type';
    is $r->{logo_sha256}, sha256_hex($clean), 'sha of the stored bytes';
    is $tenant->brand($db)->{logo_url}, "/brand/logo/$r->{logo_sha256}.svg", 'URL';
};

subtest 'PNG and WebP logos get their own extensions' => sub {
    my $tenant = fresh_tenant();
    $tenant->set_brand( $db, { logo => png(), logo_type => 'image/png' }, $admin->id );
    is $tenant->brand($db)->{logo_url}, '/brand/logo/' . sha256_hex(png()) . '.png', 'png';
    $tenant->set_brand( $db, { logo => webp(), logo_type => 'image/webp' }, $admin->id );
    is $tenant->brand($db)->{logo_url}, '/brand/logo/' . sha256_hex(webp()) . '.webp', 'webp';
    is_deeply $tenant->logo_bytes( $db, sha256_hex(webp()) ), { bytes => webp(), type => 'image/webp' },
        'logo_bytes returns the bytes and type';
};

subtest 'an SVG the allowlist refuses is not stored' => sub {
    my $tenant = fresh_tenant();
    eval {
        $tenant->set_brand( $db,
            { logo => q{<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>}, logo_type => 'image/svg+xml' },
            $admin->id );
    };
    like $@, qr/SVG logo refused/, 'refused by the SVG allowlist';
    ok !row($tenant), 'nothing stored';
};

subtest 'logo => undef clears all three logo columns' => sub {
    my $tenant = fresh_tenant();
    $tenant->set_brand( $db, { display_name => 'Kept', logo => png(), logo_type => 'image/png' }, $admin->id );
    $tenant->set_brand( $db, { logo => undef }, $admin->id );
    my $r = row($tenant);
    is $r->{$_}, undef, "$_ cleared" for qw(logo logo_type logo_sha256);
    is $r->{display_name}, 'Kept', 'the other fields stay';
    is $tenant->brand($db)->{logo_url}, undef, 'no URL';
};

subtest 'each field falls back on its own' => sub {
    my $tenant = fresh_tenant();
    $tenant->set_brand( $db, { display_name => 'Audit Arts' }, $admin->id );
    is_deeply $tenant->brand($db),
        { display_name => 'Audit Arts', logo_url => undef, accent => undef, accent_dark => undef },
        'name only';

    $tenant->set_brand( $db, { display_name => undef, accent_color => '#bf349a' }, $admin->id );
    my $b = $tenant->brand($db);
    is $b->{display_name}, $tenant->name, 'name falls back while the accent is set';
    is $b->{accent},       '#bf349a',     'accent kept';
    is $b->{logo_url},     undef,         'no logo';

    $tenant->set_brand( $db, { accent_color => undef, logo => png(), logo_type => 'image/png' }, $admin->id );
    $b = $tenant->brand($db);
    is $b->{accent},      undef, 'accent falls back while the logo is set';
    is $b->{accent_dark}, undef, 'and so does its dark variant';
    like $b->{logo_url}, qr{\.png\z}, 'logo kept';
};

subtest 'blank display name falls back' => sub {
    my $tenant = fresh_tenant();
    for my $blank ( '', '   ', "\t\n" ) {
        $tenant->set_brand( $db, { display_name => $blank }, $admin->id );
        is $tenant->brand($db)->{display_name}, $tenant->name, 'blank ' . length($blank) . ' falls back';
    }
    $tenant->set_brand( $db, { display_name => '  Audit Arts  ' }, $admin->id );
    is $tenant->brand($db)->{display_name}, 'Audit Arts', 'surrounding whitespace trimmed';
    eval { $tenant->set_brand( $db, { display_name => 'x' x 81 }, $admin->id ) };
    like $@, qr/display name.*80/, 'too long is refused by the DAO';
};

subtest 'a tenant-local admin can save' => sub {
    my $tenant    = fresh_tenant();
    my $tenant_db = Registry::DAO->new( url => $test_db->uri, schema => $tenant->slug )->db;
    my $local     = Registry::DAO::User->create( $tenant_db,
        { username => 'local_admin', name => 'Local Admin', email => 'local@test.local', user_type => 'admin' } );
    ok !$db->query( 'SELECT 1 FROM registry.users WHERE id = ?', $local->id )->array, 'not in registry.users';
    $tenant->set_brand( $tenant_db, { display_name => 'Local Arts' }, $local->id );
    is $tenant->brand($tenant_db)->{display_name}, 'Local Arts', 'saved';
    is row($tenant)->{updated_by}, $local->id, 'updated_by names the local admin';
};

subtest 'logo size boundary' => sub {
    my $tenant = fresh_tenant();
    my $max    = png(262144);
    is length $max, 262144, 'fixture is exactly 256KB';
    ok eval { $tenant->set_brand( $db, { logo => $max, logo_type => 'image/png' }, $admin->id ); 1 },
        '262144 bytes accepted' or diag $@;
    is row($tenant)->{logo_sha256}, sha256_hex($max), 'stored';

    my $over = png(262145);
    eval { $tenant->set_brand( $db, { logo => $over, logo_type => 'image/png' }, $admin->id ) };
    like $@, qr/logo is larger than 262144 bytes/, '262145 bytes refused';
    is row($tenant)->{logo_sha256}, sha256_hex($max), 'the previous logo stays';

    eval { $tenant->set_brand( $db, { logo => '', logo_type => 'image/png' }, $admin->id ) };
    like $@, qr/logo is empty/, 'zero bytes refused';
    is row($tenant)->{logo_sha256}, sha256_hex($max), 'the previous logo stays';
};

subtest 'oversized SVG is refused before cleaning' => sub {
    my $tenant = fresh_tenant();
    # A script the allowlist would refuse: the size message proves clean never ran.
    my $open  = q{<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script><!-- };
    my $close = q{ --></svg>};
    my $over  = $open . ( 'x' x ( 262145 - length($open) - length($close) ) ) . $close;
    is length $over, 262145, 'fixture is one byte over 256KB';
    eval { $tenant->set_brand( $db, { logo => $over, logo_type => 'image/svg+xml' }, $admin->id ) };
    like $@, qr/logo is larger than 262144 bytes/, 'refused by size';
    unlike $@, qr/SVG logo refused|once cleaned/, 'not by the allowlist';
    ok !row($tenant), 'nothing stored';
};

subtest 'display name refuses control characters' => sub {
    my $tenant = fresh_tenant();
    $tenant->set_brand( $db, { display_name => 'Before' }, $admin->id );
    my $before = row($tenant);
    for my $bad ( "Nul\0Arts", "Bell\aArts", "Tab\tArts", "Line\nArts", "Escape\e[31mArts", "Del\x7fArts", "C1\x{85}Arts" ) {
        my $label = $bad =~ s/([^\x20-\x7e])/sprintf '\\x{%x}', ord $1/ger;
        my $ok = eval { $tenant->set_brand( $db, { display_name => $bad }, $admin->id ); 1 };
        ok !$ok, "$label refused";
        like $@, qr/display name contains control characters/, "$label: the DAO's message";
        unlike $@, qr/DBD::Pg/, "$label: not a database error";
        is_deeply row($tenant), $before, "$label: the row is unchanged";
    }
};

subtest 'refuses logos whose bytes contradict their type' => sub {
    my $tenant = fresh_tenant();
    my %cases = (
        'SVG declared as PNG'        => [ $SVG,                                    'image/png' ],
        'HTML declared as PNG'       => [ '<html><script>alert(1)</script></html>', 'image/png' ],
        'PNG declared as WebP'       => [ png(),                                   'image/webp' ],
        'a GIF declared as a GIF'    => [ "GIF89a\1\0\1\0\0\0\0;",                 'image/gif' ],
        'a GIF declared as PNG'      => [ "GIF89a\1\0\1\0\0\0\0;",                 'image/png' ],
        'PNG header then HTML'       => [ "\x89PNG\r\n\x1a\n<html><script>alert(1)</script></html>", 'image/png' ],
        'PNG then trailing HTML'     => [ png() . '<html><script>alert(1)</script></html>',          'image/png' ],
        'WebP header then HTML'      => [ "RIFF\x20\0\0\0WEBP<html><script>alert(1)</script>",       'image/webp' ],
        'PNG with no declared type'  => [ png(),                                   undef ],
    );
    for my $name ( sort keys %cases ) {
        my ( $bytes, $type ) = $cases{$name}->@*;
        my $ok = eval { $tenant->set_brand( $db, { logo => $bytes, logo_type => $type }, $admin->id ); 1 };
        ok !$ok, "$name refused";
        like $@, qr/logo/, "$name: the message is about the logo";
    }
    ok !row($tenant), 'nothing stored';
};

subtest 'refused set_brand is atomic' => sub {
    my $tenant = fresh_tenant();
    $tenant->set_brand( $db, { display_name => 'Before', accent_color => '#bf349a' }, $admin->id );
    my $before = $tenant->brand($db);

    eval { $tenant->set_brand( $db, { display_name => 'After', accent_color => '#f7e8f2' }, $admin->id ) };
    ok $@, 'a refused accent dies';
    is_deeply $tenant->brand($db), $before, 'neither field changed';

    eval {
        $tenant->set_brand( $db,
            { display_name => 'After', logo => '<svg xmlns="http://www.w3.org/2000/svg"><foreignObject/></svg>', logo_type => 'image/svg+xml' },
            $admin->id );
    };
    ok $@, 'a refused SVG dies';
    is_deeply $tenant->brand($db), $before, 'neither field changed';
};

subtest 'logo_bytes refuses stale and malformed shas' => sub {
    my $tenant = fresh_tenant();
    $tenant->set_brand( $db, { logo => png(), logo_type => 'image/png' }, $admin->id );
    my $old = sha256_hex(png());
    ok !exists $tenant->brand($db)->{logo}, 'brand carries no logo bytes';
    ok $tenant->logo_bytes( $db, $old ), 'the current sha answers';

    $tenant->set_brand( $db, { logo => webp(), logo_type => 'image/webp' }, $admin->id );
    is $tenant->logo_bytes( $db, $old ), undef, 'a replaced logo\'s old sha answers nothing';
    my $new = sha256_hex(webp());
    for my $bad ( uc($new), 'not-a-sha', 'z' x 64, '', undef, "$new\n", "$new'; --" ) {
        my $got = eval { $tenant->logo_bytes( $db, $bad ) };
        is $@, '', 'no error for ' . ( $bad // 'undef' ) =~ s/\n/\\n/r;
        is $got, undef, 'and nothing returned';
    }
};

subtest 'set_brand stays within its tenant (A14)' => sub {
    my $ta = fresh_tenant();
    my $tb = fresh_tenant();
    $tb->set_brand( $db, { display_name => 'B Arts', accent_color => '#bf349a' }, $admin->id );
    my $b_before = row($tb);

    $ta->set_brand( $db, { display_name => 'A Arts', logo => png(), logo_type => 'image/png' }, $admin->id );
    is_deeply row($tb), $b_before, "A's set_brand leaves B's row alone";
    $ta->set_brand( $db, { logo => undef, accent_color => undef }, $admin->id );
    is_deeply row($tb), $b_before, "and so does A clearing its own";

    $ta->set_brand( $db, { logo => png(), logo_type => 'image/png' }, $admin->id );
    my $a_sha = row($ta)->{logo_sha256};
    ok $ta->logo_bytes( $db, $a_sha ), "A's sha on A answers";
    is $tb->logo_bytes( $db, $a_sha ), undef, "A's sha on B answers nothing";
};

subtest 'concurrent set_brand leaves one row' => sub {
    my $tenant = fresh_tenant();
    my %write = (
        parent => { display_name => 'Parent Arts', accent_color => '#bf349a', logo => png(),  logo_type => 'image/png' },
        child  => { display_name => 'Child Arts',  accent_color => '#1a5fb4', logo => webp(), logo_type => 'image/webp' },
    );
    for my $round ( 1 .. 5 ) {
        $db->query( 'DELETE FROM registry.tenant_brands WHERE tenant_id = ?', $tenant->id );
        pipe( my $reads, my $writes ) or die "pipe: $!";
        my $pid = fork() // die "fork: $!";
        unless ($pid) {
            forget_inherited_handles();
            close $reads;
            my $cdb = Registry::DAO->new( url => $test_db->uri )->db;
            my $ok  = eval { $tenant->set_brand( $cdb, $write{child}, $admin->id ); 1 };
            print $writes( $ok ? 'ok' : "died: $@" );
            close $writes;
            POSIX::_exit(0);
        }
        close $writes;
        my $pdb = Registry::DAO->new( url => $test_db->uri )->db;
        my $ok  = eval { $tenant->set_brand( $pdb, $write{parent}, $admin->id ); 1 };
        my $err = $@;
        reap($pid);
        my $theirs = do { local $/; readline $reads };
        ok $ok, "round $round: the parent's write succeeds" or diag $err;
        is $theirs, 'ok', "round $round: the child's write succeeds";

        my $rows = $db->query( 'SELECT * FROM registry.tenant_brands WHERE tenant_id = ?', $tenant->id )->hashes;
        is $rows->size, 1, "round $round: one row";
        my $r      = $rows->first;
        my ($who)  = grep { $write{$_}{display_name} eq $r->{display_name} } keys %write;
        ok $who, "round $round: the row is one of the writes";
        my $w = $write{ $who // 'parent' };
        is $r->{accent_color}, $w->{accent_color},          "round $round: its accent";
        is $r->{logo_type},    $w->{logo_type},             "round $round: its logo type";
        is $r->{logo_sha256},  sha256_hex( $w->{logo} ),    "round $round: its logo";
    }
};

done_testing;
