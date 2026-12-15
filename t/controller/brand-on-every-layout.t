#!/usr/bin/env perl
# ABOUTME: Every layout shows the brand of the tenant whose host it is: name in <title> and the brand element,
# ABOUTME: logo, accent <style> and "Powered by Registry" on tenant hosts; escaped, unset and per-request.
use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows join_tenant );
use Test::Registry::Connector qw( connector_tenant );
use Test::Registry::SoloVersion qw( accept_solo );
use Mojo::DOM;
use Registry::Brand::Contrast qw(dark_variant);
use Registry::DAO::Tenant;
use Registry::DAO::User;

local $ENV{REGISTRY_BASE_DOMAINS}        = 'localhost';
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;

import_all_workflows($dao);

my $SVG = q{<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><rect width="10" height="10" fill="#bf349a"/></svg>};
my %SPEC = (
    audita => { display_name => 'Audit Arts',  accent_color => '#8c2771', logo => $SVG, logo_type => 'image/svg+xml' },
    auditb => { display_name => 'Brook Books', accent_color => '#1d5b79' },
    auditx => { display_name => '<script>alert(1)</script>', logo => $SVG, logo_type => 'image/svg+xml' },
    auditu => { display_name => 'Unset Arts' },
    auditn => undef,    # no brand row: the tenant's own name
);
# One admin of every tenant, so one signed-in app instance serves every host.
my $admin = Registry::DAO::User->create( $db, {
    username => 'audit_admin', name => 'Audit Admin', user_type => 'admin', email => 'audit_admin@connector.test',
} );
my %T;
for my $slug ( sort keys %SPEC ) {
    $T{$slug} = connector_tenant( $dao, $slug );
    accept_solo( $db, $T{$slug}{tenant} );    # as signup does: the storefront's and Solo's run rights
    join_tenant( $db, $admin, 'admin', $slug );
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $slug, $admin->id );
    $T{$slug}{tenant}->set_brand( $db, $SPEC{$slug}, $T{$slug}{admin}->id ) if $SPEC{$slug};
    $T{$slug}{brand} = $T{$slug}{tenant}->brand($db);
}

my $platform = Registry::DAO::Tenant->find( $db, { slug => 'registry' } );
$platform->set_brand( $db, { display_name => 'Audit Platform' }, undef );

# One app instance for the whole file, so the stash cache is exercised across requests.
my $t = Test::Registry::Mojo->new('Registry');
$t->ua->max_redirects(0);
authenticate_as( $t, $admin );

# The teacher layout serves no route, so it is rendered directly for a request to $host.
sub teacher_layout ($host) {
    my $c = $t->app->build_controller;
    $c->req->headers->host($host);
    $c->req->url->parse("http://$host/");
    $c->render( template => 'layouts/teacher' );
    return $c->res->text;
}

# { layout => html } for one page per layout on $slug's host.
sub pages ($slug) {
    my $host = "$slug.localhost";
    my %html;
    for my $page (
        [ dashboard  => '/admin/brand' ],
        [ default    => '/terms' ],
        [ workflow   => '/user-creation' ],
        [ storefront => '/' ],
    ) {
        my ( $layout, $path ) = @$page;
        $t->get_ok( $path => { Host => $host } )->status_is( 200, "$layout page $path on $host" );
        $html{$layout} = $t->tx->res->text;
    }
    $html{teacher} = teacher_layout($host);
    return \%html;
}

sub platform_pages ($host) {
    my %html;
    for my $page ( [ default => '/terms' ], [ storefront => '/' ] ) {
        my ( $layout, $path ) = @$page;
        $t->get_ok( $path => { Host => $host } )->status_is( 200, "$layout page $path on $host" );
        $html{$layout} = $t->tx->res->text;
    }
    $html{teacher} = teacher_layout($host);
    return \%html;
}

sub squish ($s) { $s =~ s/\A\s+|\s+\z//gr =~ s/\s+/ /gr }

sub brand_element ($dom) { $dom->at('[data-brand]') }

sub styles ($dom) { join "\n", $dom->find('style')->map('text')->each }

sub powered_by ($dom) {
    scalar grep { $_->all_text =~ /Powered by Registry/ } $dom->find('footer')->each;
}

subtest 'every layout carries the tenant name, logo, accent and footer' => sub {
    my $brand = $T{audita}{brand};
    my $pages = pages('audita');
    for my $layout ( sort keys %$pages ) {
        my $html = $pages->{$layout};
        my $dom  = Mojo::DOM->new($html);
        like $dom->at('title')->text, qr/\QAudit Arts\E/, "$layout: the name is in <title>";
        my $el = brand_element($dom);
        ok $el, "$layout: a brand element" or next;
        like squish( $el->all_text ), qr/\QAudit Arts\E/, "$layout: the name is in the brand element";
        my $img = $el->at('img');
        ok $img, "$layout: the brand element shows the logo" or next;
        is $img->attr('src'), $brand->{logo_url}, "$layout: the logo is served by its sha";
        is $img->attr('alt'), 'Audit Arts', "$layout: the logo's alt is the display name";
        unlike $html, qr/tiny art empire/i, "$layout: no 'Tiny Art Empire' anywhere";
        ok powered_by($dom), "$layout: 'Powered by Registry' is in the footer";
        my $css = styles($dom);
        like $css, qr/:root\s*\{[^}]*--color-primary:\s*#8c2771;/, "$layout: the accent sets --color-primary";
        like $css, qr/\[data-theme="dark"\][^{]*\{[^}]*--color-primary:\s*#8c2771;/,
            "$layout: the accent sets --color-primary in the dark scheme";
        my $dark = dark_variant('#8c2771');
        like $css, qr/\[data-theme="dark"\][^{]*\{[^}]*--color-link:\s*\Q$dark\E;/,
            "$layout: accent_dark sets the dark-scheme --color-link";
        unlike $css, qr/(?::root|\[data-theme="dark"\])[^{]*\{[^}]*--color-primary-(?:hover|dark|light)\s*:/,
            "$layout: the derived primaries stay the design system's";
    }
};

subtest 'display name is escaped on every layout' => sub {
    my $name  = '<script>alert(1)</script>';
    my $pages = pages('auditx');
    for my $layout ( sort keys %$pages ) {
        my $html = $pages->{$layout};
        my $dom  = Mojo::DOM->new($html);
        unlike $html, qr/<script>alert\(1\)/, "$layout: the name is never raw markup";
        ok !( grep { $_->text =~ /alert\(1\)/ } $dom->find('script')->each ), "$layout: no script carries it";
        like $dom->at('title')->text, qr/\Q$name\E/, "$layout: escaped in <title>";
        my $el = brand_element($dom);
        ok $el, "$layout: a brand element" or next;
        like $el->all_text, qr/\Q$name\E/, "$layout: escaped in the brand element";
        is $el->at('img') && $el->at('img')->attr('alt'), $name, "$layout: escaped in the logo's alt";
    }
};

subtest 'unset fields emit nothing' => sub {
    my $pages = pages('auditu');
    for my $layout ( sort keys %$pages ) {
        my $dom = Mojo::DOM->new( $pages->{$layout} );
        my $css = styles($dom);
        unlike $css, qr/--color-primary\s*:/, "$layout: no <style> overrides --color-primary";
        unlike $css, qr/--color-link\s*:/,    "$layout: no <style> overrides --color-link";
        ok !$dom->at('img[src^="/brand/logo/"]'), "$layout: no <img> points at /brand/logo/";
        like squish( brand_element($dom)->all_text ), qr/\QUnset Arts\E/, "$layout: the name still shows";
    }
};

subtest 'brand does not leak between hosts' => sub {
    my $a = pages('audita');
    my $b = pages('auditb');
    my $dark_a = dark_variant('#8c2771');
    my $dark_b = dark_variant('#1d5b79');
    for my $layout ( sort keys %$a ) {
        like $a->{$layout},   qr/Audit Arts/,  "$layout: A's page shows A's name";
        unlike $a->{$layout}, qr/Brook Books/, "$layout: A's page does not show B's name";
        like $b->{$layout},   qr/Brook Books/, "$layout: B's page shows B's name";
        unlike $b->{$layout}, qr/Audit Arts/,  "$layout: B's page does not show A's name";
        my $css_a = styles( Mojo::DOM->new( $a->{$layout} ) );
        my $css_b = styles( Mojo::DOM->new( $b->{$layout} ) );
        like $css_b,   qr/#1d5b79/,              "$layout: B's page carries B's accent";
        unlike $css_b, qr/#8c2771|\Q$dark_a\E/i, "$layout: B's page carries none of A's accent";
        unlike $css_a, qr/#1d5b79|\Q$dark_b\E/i, "$layout: A's page carries none of B's accent";
        unlike $b->{$layout}, qr{\Q$T{audita}{brand}{logo_url}\E}, "$layout: B's page does not show A's logo";
    }
};

subtest 'platform and fallback brand' => sub {
    for my $host ( 'localhost', 'unknown-host.example' ) {
        my $pages = platform_pages($host);
        for my $layout ( sort keys %$pages ) {
            my $dom = Mojo::DOM->new( $pages->{$layout} );
            like $dom->at('title')->text, qr/Audit Platform/, "$host $layout: the platform's display name is in <title>";
            like squish( brand_element($dom)->all_text ), qr/Audit Platform/, "$host $layout: and in the brand element";
            ok !powered_by($dom), "$host $layout: no 'Powered by Registry'";
            unlike $pages->{$layout}, qr/Powered by Registry/, "$host $layout: not anywhere on the page";
        }
    }

    my $name  = $T{auditn}{tenant}->name;
    my $pages = pages('auditn');
    for my $layout ( sort keys %$pages ) {
        my $dom = Mojo::DOM->new( $pages->{$layout} );
        like $dom->at('title')->text, qr/\Q$name\E/, "$layout: a tenant with no brand row shows its name in <title>";
        like squish( brand_element($dom)->all_text ), qr/\Q$name\E/, "$layout: and in the brand element";
        ok powered_by($dom), "$layout: 'Powered by Registry' on its host";
    }
};

# Last, because it drops the brand table out from under the app.
subtest 'error page renders when the brand cannot be read' => sub {
    local $ENV{MOJO_SECRET} = 'brand-error-page-test-secret';
    my $prod = Test::Registry::Mojo->new( Registry->new( mode => 'production' ) );
    $prod->app->routes->get( '/test-only/boom' => sub { die "boom\n" } );
    my $log = '';
    open my $fh, '>', \$log or die "cannot open scalar handle: $!";
    $prod->app->log->handle($fh);
    $prod->app->log->level('error');    # Test::Registry::DB quiets the log to fatal

    $db->query('DROP TABLE registry.tenant_brands CASCADE');

    my $host = 'audita.localhost';
    my $name = $T{audita}{tenant}->name;
    for my $case ( [ '/no-such-page', 404, 'Not found' ], [ '/test-only/boom', 500, 'Something went wrong' ] ) {
        my ( $path, $status, $title ) = @$case;
        $prod->get_ok( $path => { Host => $host } )->status_is( $status, "$path answers $status" );
        my $dom = Mojo::DOM->new( $prod->tx->res->text );
        ok $dom->at('.error-page'), "$path: Registry's own error page, not Mojolicious's built-in one";
        like $dom->at('title')->text, qr/\Q$title\E/, "$path: the page's title";
        like $dom->at('title')->text, qr/\Q$name\E/, "$path: the tenant's name stands in for the brand";
        like squish( brand_element($dom)->all_text ), qr/\Q$name\E/, "$path: and in the brand element";
    }
    like $log, qr/brand/i, 'the failed brand read is logged';
};

done_testing;
