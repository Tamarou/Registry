#!/usr/bin/env perl
# ABOUTME: Each template moved onto the shell (@MOVED) renders in layouts/app or layouts/workflow and uses no app.css section 13 class.
# ABOUTME: Section 13 is read from app.css itself, so the list cannot drift; and no deleted platform/* template is still named.
use 5.42.0;
use warnings;
use Test::More;
use Mojo::File qw( path );
use experimental 'signatures';

# The templates on the shell, batch by batch (ADR 008 decision 8: a template
# moving to the shell drops the helper classes in the same change).
my @MOVED = (

    # The landing pages of PR 3 and the homes of PR 4.
    qw(
      templates/offer-publishing/index.html.ep
      templates/platform-dashboard/index.html.ep
      templates/platform-revenue/index.html.ep
      templates/platform-runbook/index.html.ep
      templates/platform-settings/index.html.ep
      templates/platform-tenants/index.html.ep
      templates/platform-usage/index.html.ep
      templates/user-creation/index.html.ep
    ),

    # admin/*
    qw(
      templates/admin/brand/index.html.ep
      templates/admin/connections/index.html.ep
      templates/admin/domains/_row.html.ep
      templates/admin/domains/dns_instructions.html.ep
      templates/admin/domains/index.html.ep
    ),

    # admin-dashboard/*
    qw(
      templates/admin-dashboard/_bulk_allowance.html.ep
      templates/admin-dashboard/dashboard-overview.html.ep
      templates/admin-dashboard/edit_session.html.ep
      templates/admin-dashboard/messages.html.ep
      templates/admin-dashboard/outstanding_instalments.html.ep
      templates/admin-dashboard/pending_requests.html.ep
      templates/admin-dashboard/program_overview.html.ep
      templates/admin-dashboard/recent_notifications.html.ep
      templates/admin-dashboard/todays_events.html.ep
      templates/admin-dashboard/waitlist_management.html.ep
    ),

    # teacher/*
    qw(
      templates/teacher/attendance.html.ep
    ),

    # parent_dashboard/*, the family home's panels
    qw(
      templates/parent_dashboard/bookings.html.ep
      templates/parent_dashboard/messages.html.ep
      templates/parent_dashboard/recent_attendance.html.ep
      templates/parent_dashboard/upcoming_events.html.ep
    ),

    # messages/*
    qw(
      templates/messages/compose.html.ep
      templates/messages/parent_inbox.html.ep
      templates/messages/show.html.ep
    ),

    # waitlist/*
    qw(
      templates/waitlist/expired.html.ep
      templates/waitlist/offer.html.ep
      templates/waitlist/parent_status.html.ep
    ),

    # auth/*
    qw(
      templates/auth/login.html.ep
      templates/auth/magic-link-confirm.html.ep
      templates/auth/magic-link-error.html.ep
      templates/auth/magic-link-sent.html.ep
      templates/auth/register-passkey.html.ep
      templates/auth/verify-email.html.ep
    ),

    # oauth/*
    qw(
      templates/oauth/consent.html.ep
      templates/oauth/error.html.ep
    ),

    # locations, terms and the error pages
    qw(
      templates/exception.html.ep
      templates/exception.production.html.ep
      templates/locations/show.html.ep
      templates/not_found.html.ep
      templates/terms.html.ep
      templates/workflow-not-included.html.ep
    ),

    # The storefronts and the landing page, which keep no_container and their background effects
    qw(
      templates/index.html.ep
      templates/registry-storefront/landing.html.ep
      templates/tenant-storefront/program-listing.html.ep
    ),
);

# The platform/* templates no route or render reaches any more, deleted: the five
# screens became page workflows (templates/platform-*/index) in PR 3, and the
# screens' own nav went when they moved onto the shell, whose menu is the
# platform home's.
my @DELETED_PLATFORM = qw( platform/_nav platform/revenue platform/runbook platform/settings
  platform/tenants platform/usage );

# Each place $text names template $name: the name not inside a longer path or
# word, so the route /platform/revenue is not the template platform/revenue.
sub template_references ( $text, $name ) {
    my @lines = split /\n/, $text;
    return grep { $lines[$_] =~ m{(?<![\w/.-])\Q$name\E(?![\w-])} } 0 .. $#lines;
}

# The layouts a moved template may name.
my %SHELL = map { $_ => 1 } qw( app workflow );

# The classes app.css section 13 (UTILITY CLASSES) defines.
sub section_13_classes ($css) {
    my ($section) = $css =~ /^\s*13\. UTILITY CLASSES\b(.*?)^\s*14\. STATE CLASSES\b/ms;
    return {} unless defined $section;
    return { map { $_ => 1 } $section =~ /^\.([A-Za-z0-9_-]+)/mg };
}

# What a template does that the shell forbids: each section 13 class it names as a
# whole token of a class attribute (`class="..."`, `class='...'`, a tag helper's
# `class => '...'`, `className = '...'`) or of a classList call, and each layout
# it names other than the shell's. `%#` comment lines never render, so they are skipped.
sub offences ( $text, $classes ) {
    my $code = join "\n", grep { !/\A\s*%#/ } split /\n/, $text;
    my @found;
    while ( $code =~ /\bclass(?:Name)?\s*=>?\s*(?:"([^"]*)"|'([^']*)')|\bclassList\.(?:add|remove|toggle|replace)\s*\(([^)]*)\)/g ) {
        my $value = join ' ', grep {defined} $1, $2, $3;
        push @found, map {"class $_"} grep { $classes->{$_} } split /[^A-Za-z0-9_-]+/, $value;
    }
    while ( $code =~ /\b(?:layout\s*(?:=>\s*|\(\s*)?|extends\s*\(?\s*)['"](?:layouts\/)?([\w-]+)['"]/g ) {
        push @found, "layout $1" unless $SHELL{$1};
    }
    return @found;
}

# The problems with a moved entry: it is missing, or it offends.
sub moved_problems ( $file, $classes ) {
    my $path = path($file);
    return ('no such file: drop it from @MOVED') unless -f $path;
    return offences( $path->slurp('UTF-8'), $classes );
}

my $classes = section_13_classes( path('public/css/app.css')->slurp('UTF-8') );

subtest 'section 13 is read from app.css' => sub {
    cmp_ok scalar keys %$classes, '>', 50, 'its classes are found';
    ok $classes->{'mt-4'},     'a spacing helper is one';
    ok !$classes->{hidden},    '.hidden, a section 14 state class, is not';
    ok !$classes->{'shell'},   'a shell class is not';
};

subtest 'checker flags helpers and old layouts' => sub {
    is_deeply [ offences( qq{<p class="lead mt-4 note">x</p>}, $classes ) ], ['class mt-4'],
      'a section 13 class in a class="..." list';
    is_deeply [ offences( qq{<p class='text-secondary'>x</p>}, $classes ) ], ['class text-secondary'],
      "in a class='...' list";
    is_deeply [ offences( qq{%= link_to Home => '/' => (class => 'btn d-flex')}, $classes ) ], ['class d-flex'],
      "inside a tag helper's class =>";
    is_deeply [ offences( qq{<script>el.classList.add('d-none')</script>}, $classes ) ], ['class d-none'],
      'in a classList call';
    is_deeply [ offences( qq{% layout 'dashboard';\n<p>x</p>}, $classes ) ], ['layout dashboard'], q{layout 'dashboard'};
    is_deeply [ offences( qq{% extends 'layouts/default';\n<p>x</p>}, $classes ) ], ['layout default'],
      q{extends 'layouts/default'};
    is_deeply [ offences( qq{% layout "teacher";}, $classes ) ], ['layout teacher'], 'a double-quoted layout';
    is_deeply [ offences( qq{<p class="hidden">x</p>}, $classes ) ], [], '.hidden is not flagged';
    is_deeply [ offences( qq{<p class="text-secondary-note mt-40 my-mt-4">x</p>}, $classes ) ], [],
      'a class containing a helper as a substring is not flagged';
    is_deeply [ offences( qq{% layout 'app';\n% extends 'layouts/workflow';}, $classes ) ], [], 'the shell layouts pass';
    is_deeply [ offences( qq{%# was layout 'dashboard', class="mt-4"\n<p>x</p>}, $classes ) ], [],
      'a %# comment is not flagged';
};

subtest 'stale moved entries fail' => sub {
    my @problems = moved_problems( 'templates/no-such-page/index.html.ep', $classes );
    is scalar @problems, 1, 'a missing file is a problem';
    like $problems[0], qr/no such file/, 'named as missing';
};

subtest 'no deleted platform template is referenced' => sub {
    is_deeply [ template_references( qq{x\n%= include 'platform/_nav'\n}, 'platform/_nav' ) ], [1],
      'an include names it';
    is_deeply [ template_references( qq{render( template => "platform/usage" )}, 'platform/usage' ) ], [0],
      'a render names it';
    is_deeply [ template_references( qq{\$r->get('/platform/usage')}, 'platform/usage' ) ], [],
      'a route path is not the template';
    is_deeply [ template_references( qq{'platform/usage-limits' 'platform/usages'}, 'platform/usage' ) ], [],
      'nor is a longer name';

    my @sources = grep {/\.(?:pm|pl|ep|ya?ml)\z/}
      map { path($_)->list_tree->map('to_string')->each } qw( lib templates workflows );
    cmp_ok scalar @sources, '>', 100, 'the sources are found';
    for my $name (@DELETED_PLATFORM) {
        ok !-e "templates/$name.html.ep", "templates/$name.html.ep is deleted";
        my @named = map {
            my $file = $_;
            map { "$file:" . ( $_ + 1 ) } template_references( path($file)->slurp('UTF-8'), $name )
        } @sources;
        is_deeply \@named, [], "nothing names $name" or diag join "\n", @named;
    }
};

subtest 'every moved template uses the shell' => sub {
    my %seen;
    for my $file (@MOVED) {
        ok !$seen{$file}++, "$file is listed once";
        my @problems = moved_problems( $file, $classes );
        is_deeply \@problems, [], $file or diag join "\n", @problems;
    }
};

done_testing;
