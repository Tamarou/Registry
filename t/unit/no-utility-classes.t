#!/usr/bin/env perl
# ABOUTME: Every template renders in layouts/app or layouts/workflow and uses no class of the removed app.css section 13;
# ABOUTME: the old layouts, section 13 and the deleted platform/* templates are gone, and scripts toggle only defined classes.
use 5.42.0;
use warnings;
use Test::More;
use Mojo::File qw( path );
use experimental 'signatures';
use lib qw(t/lib);
use Test::Registry::UtilityClasses qw( utility_classes );

# The templates on the shell, batch by batch (ADR 008 decision 8: a template
# moving to the shell drops the helper classes in the same change). Every
# template is here: a new one joins the list.
my @MOVED = (

    # The shell itself: its layouts, its menu, the brand it carries and the 403 page.
    qw(
      templates/brand/_head.html.ep
      templates/brand/_mark.html.ep
      templates/errors/_home_link.html.ep
      templates/errors/_session_ended.html.ep
      templates/errors/forbidden.html.ep
      templates/errors/session_ended.html.ep
      templates/layouts/_menu.html.ep
      templates/layouts/app.html.ep
      templates/layouts/workflow.html.ep
    ),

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
      templates/admin/messaging/index.html.ep
    ),

    # admin-dashboard/*
    qw(
      templates/admin-dashboard/_bulk_allowance.html.ep
      templates/admin-dashboard/_not_loaded.html.ep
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
      templates/saved-before.html.ep
    ),

    # The platform's storefront, which keeps no_container and its background effects
    qw(
      templates/registry-storefront/landing.html.ep
    ),

    # The workflow step templates and the outcome form
    qw(
      templates/entitlement-change/_another_place.html.ep
      templates/entitlement-change/_errors.html.ep
      templates/entitlement-change/_outcome.html.ep
      templates/entitlement-change/await-approval.html.ep
      templates/entitlement-change/choose-destination.html.ep
      templates/entitlement-change/choose-target.html.ep
      templates/entitlement-change/complete-change.html.ep
      templates/entitlement-change/decide.html.ep
      templates/entitlement-change/done.html.ep
      templates/entitlement-change/hold-target.html.ep
      templates/entitlement-change/pay.html.ep
      templates/entitlement-decision/_change.html.ep
      templates/entitlement-decision/_errors.html.ep
      templates/entitlement-decision/decide.html.ep
      templates/entitlement-decision/done.html.ep
      templates/entitlement-refund/_errors.html.ep
      templates/entitlement-refund/apply.html.ep
      templates/entitlement-refund/await-approval.html.ep
      templates/entitlement-refund/choose.html.ep
      templates/entitlement-refund/decide.html.ep
      templates/entitlement-refund/done.html.ep
      templates/entitlement-stripe-move/apply-refund.html.ep
      templates/in-studio-booking/_errors.html.ep
      templates/in-studio-booking/account.html.ep
      templates/in-studio-booking/complete.html.ep
      templates/in-studio-booking/done.html.ep
      templates/in-studio-booking/hold.html.ep
      templates/in-studio-booking/occurrence.html.ep
      templates/in-studio-booking/offer.html.ep
      templates/in-studio-booking/payment.html.ep
      templates/in-studio-class-setup/change-policy.html.ep
      templates/in-studio-class-setup/class.html.ep
      templates/in-studio-class-setup/complete.html.ep
      templates/in-studio-class-setup/expiry-policy.html.ep
      templates/in-studio-class-setup/offer-basics.html.ep
      templates/in-studio-class-setup/offer-price.html.ep
      templates/in-studio-class-setup/one-time-payment.html.ep
      templates/in-studio-class-setup/publish.html.ep
      templates/in-studio-class-setup/refund-policy.html.ep
      templates/in-studio-class-setup/use-policy.html.ep
      templates/in-studio-day-view/day.html.ep
      templates/in-studio-schedule/complete.html.ep
      templates/in-studio-schedule/schedule.html.ep
      templates/location-management/complete.html.ep
      templates/location-management/list-or-create.html.ep
      templates/location-management/select-contact.html.ep
      templates/makeup-booking/credit.html.ep
      templates/makeup-booking/done.html.ep
      templates/makeup-booking/occurrence.html.ep
      templates/offer-publishing/_changed.html.ep
      templates/offer-publishing/change-policy.html.ep
      templates/offer-publishing/complete.html.ep
      templates/offer-publishing/expiry-policy.html.ep
      templates/offer-publishing/offer-basics.html.ep
      templates/offer-publishing/offer-price.html.ep
      templates/offer-publishing/one-time-payment.html.ep
      templates/offer-publishing/percentage-of-sales-payment.html.ep
      templates/offer-publishing/publish.html.ep
      templates/offer-publishing/refund-policy.html.ep
      templates/offer-publishing/resource.html.ep
      templates/offer-publishing/use-policy.html.ep
      templates/page-editor/_attention.html.ep
      templates/page-editor/_closed.html.ep
      templates/page-editor/_edit.html.ep
      templates/page-editor/_errors.html.ep
      templates/page-editor/_hints.html.ep
      templates/page-editor/_history.html.ep
      templates/page-editor/_list.html.ep
      templates/page-editor/_make_own.html.ep
      templates/page-editor/ended.html.ep
      templates/page-editor/pages.html.ep
      templates/page-editor/preview.html.ep
      templates/platform-fee-refund-exception/apply.html.ep
      templates/platform-fee-refund-exception/complete.html.ep
      templates/platform-fee-refund-exception/confirm.html.ep
      templates/platform-fee-refund-exception/find-payment.html.ep
      templates/program-creation/complete.html.ep
      templates/program-creation/curriculum-details.html.ep
      templates/program-creation/program-type-selection.html.ep
      templates/program-creation/requirements-and-patterns.html.ep
      templates/program-creation/review-and-create.html.ep
      templates/program-location-assignment/choose-locations.html.ep
      templates/program-location-assignment/complete.html.ep
      templates/program-location-assignment/configure-location.html.ep
      templates/program-location-assignment/generate-events.html.ep
      templates/program-location-assignment/select-program.html.ep
      templates/program-setup/overview.html.ep
      templates/program-type-management/complete.html.ep
      templates/program-type-management/list-or-create.html.ep
      templates/program-type-management/type-details.html.ep
      templates/session-checkout/account.html.ep
      templates/session-checkout/cart.html.ep
      templates/session-checkout/children.html.ep
      templates/session-checkout/complete.html.ep
      templates/session-checkout/done.html.ep
      templates/session-checkout/hold.html.ep
      templates/session-checkout/payment.html.ep
      templates/session-setup/change-policy.html.ep
      templates/session-setup/complete.html.ep
      templates/session-setup/conditions.html.ep
      templates/session-setup/expiry-policy.html.ep
      templates/session-setup/instalment-payment.html.ep
      templates/session-setup/missed-payment-policy.html.ep
      templates/session-setup/offer-basics.html.ep
      templates/session-setup/offer-price.html.ep
      templates/session-setup/one-time-payment.html.ep
      templates/session-setup/program.html.ep
      templates/session-setup/publish.html.ep
      templates/session-setup/refund-policy.html.ep
      templates/session-setup/sessions.html.ep
      templates/session-setup/use-policy.html.ep
      templates/tenant-signup/_landing.html.ep
      templates/tenant-signup/complete.html.ep
      templates/tenant-signup/index.html.ep
      templates/tenant-signup/landing.html.ep
      templates/tenant-signup/profile.html.ep
      templates/tenant-signup/review.html.ep
      templates/tenant-signup/users.html.ep
      templates/user-creation/complete.html.ep
      templates/user-creation/info.html.ep
      templates/workflow-creation/complete.html.ep
      templates/workflow-creation/info.html.ep
      templates/workflow-creation/landing.html.ep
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

# The layouts a moved template may name, and the ones the shell replaced.
my %SHELL = map { $_ => 1 } qw( app workflow );
my @OLD_LAYOUTS = qw( dashboard default teacher );

# app.css with its comments removed, so a class named in a comment is not a rule.
sub css_rules ($css) { return $css =~ s{/\*.*?\*/}{}gsr }

# Whether a selector in $rules (css_rules) names class $class as a whole token.
sub css_defines ( $rules, $class ) { return $rules =~ /\.\Q$class\E(?![A-Za-z0-9_-])/ }

# The classes a script adds, removes, toggles or sets: each name in a string
# literal of a classList.add/remove/toggle/replace call or of a className or
# setAttribute('class', ...) assignment. A name built at run time (`${x}`, or a
# variable added on) is not a literal and is not seen.
sub toggled_classes ($code) {
    my @found;
    while ( $code =~ /\bclassList\.(?:add|remove|toggle|replace)\s*\(([^)]*)\)|\bclassName\s*=(?!=)\s*([^;\n]+)|\bsetAttribute\s*\(\s*['"]class['"]\s*,([^)]*)\)/g ) {
        my $args = join ' ', grep {defined} $1, $2, $3;
        for my $literal ( $args =~ /'([^']*)'|"([^"]*)"|`([^`]*)`/g ) {
            next unless defined $literal;
            push @found, grep { /\A[A-Za-z][A-Za-z0-9_-]*\z/ } split /\s+/, $literal =~ s/\$\{[^}]*\}/ /gr;
        }
    }
    return @found;
}

# The CSS a script writes itself, comments removed: each template literal it sets
# as the textContent of a variable holding a <style> element it created. The rest
# of the script is not read, so a selector in its code is not a rule.
sub own_css ($code) {
    my @css;
    for my $var ( $code =~ /(\w+)\s*=\s*document\.createElement\(\s*['"]style['"]\s*\)/g ) {
        push @css, $code =~ /\b\Q$var\E\.textContent\s*=\s*`([^`]*)`/g;
    }
    return css_rules( join "\n", @css );
}

# The classes a script toggles that neither $app_rules (css_rules of app.css) nor
# the script's own stylesheet defines.
sub undefined_classes ( $code, $app_rules ) {
    my $rules = join "\n", $app_rules, own_css($code);
    return grep { !css_defines( $rules, $_ ) } toggled_classes($code);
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

my $classes = { map { $_ => 1 } utility_classes() };
my $app_css = css_rules( path('public/css/app.css')->slurp('UTF-8') );

subtest 'the removed section 13 classes are frozen' => sub {
    is scalar keys %$classes, 85, 'all of them';
    ok $classes->{'mt-4'},     'a spacing helper is one';
    ok !$classes->{hidden},    '.hidden, a section 14 state class, is not';
    ok !$classes->{'shell'},   'a shell class is not';
};

subtest 'section 13 is gone from app.css' => sub {
    ok path('public/css/app.css')->slurp('UTF-8') !~ /UTILITY CLASSES/, 'its heading is gone';
    my @left = grep { css_defines( $app_css, $_ ) } sort keys %$classes;
    is_deeply \@left, [], 'no rule defines one of its classes' or diag join ' ', @left;
};

subtest 'the old layouts are gone' => sub {
    ok !-e "templates/layouts/$_.html.ep", "templates/layouts/$_.html.ep is deleted" for @OLD_LAYOUTS;
    ok !-e 'templates/brand/_footer.html.ep', 'brand/_footer, which only they included, is deleted';
    my $old = join '|', @OLD_LAYOUTS;
    my @named;
    for my $file ( grep {/\.(?:pm|pl|ep)\z/} map { path($_)->list_tree->map('to_string')->each } qw( lib templates ) ) {
        my @lines = split /\n/, path($file)->slurp('UTF-8');
        push @named, map {"$file:" . ( $_ + 1 )}
          grep { $lines[$_] =~ m{layout[ (]*.(?:$old).|layouts/(?:$old)} } 0 .. $#lines;
    }
    is_deeply \@named, [], 'no template or Perl file names one' or diag join "\n", @named;
};

subtest 'script-toggled classes stay defined' => sub {
    is_deeply [ toggled_classes(q{el.classList.add('d-none'); el.classList.toggle("is-open", on)}) ], [qw( d-none is-open )],
      'classList calls are read';
    is_deeply [ toggled_classes(q{b.className = 'btn btn-sm ' + (on ? 'btn-outline' : 'btn-primary');}) ],
      [qw( btn btn-sm btn-outline btn-primary )], 'a className assignment is read';
    is_deeply [ toggled_classes(q{if (el.className == 'x') {}; el.setAttribute('class', `card ${tone}`)}) ], ['card'],
      'a comparison is not an assignment, and a run-time name is not read';
    ok !css_defines( css_rules(".hidden { display: none; }\n/* .d-none */"), 'd-none' ),
      'a class only a comment names is not defined';

    my @scripts = grep { !m{/vendor/} && /\.js\z/ } path('public/js')->list_tree->map('to_string')->each;
    cmp_ok scalar @scripts, '>', 2, 'the scripts are found';
    my ( %toggled, %undefined );
    for my $file ( @scripts, grep {/\.ep\z/} path('templates')->list_tree->map('to_string')->each ) {
        my $code = path($file)->slurp('UTF-8');
        $toggled{$_}++ for toggled_classes($code);
        push @{ $undefined{$_} }, $file for undefined_classes( $code, $app_css );
    }
    ok $toggled{hidden}, 'scripts toggle .hidden';
    for my $class ( sort keys %toggled ) {
        ok !$undefined{$class}, "app.css, or the script that toggles it, defines .$class"
          or diag "toggled in @{ $undefined{$class} }";
    }
    my ($hidden) = $app_css =~ /(?:^|\})\s*\.hidden\s*\{([^}]*)\}/;
    like $hidden // '', qr/display\s*:\s*none/, '.hidden still hides';
};

subtest 'a class a script styles itself is accepted and no other' => sub {
    my $script = q{
        const style = document.createElement('style');
        style.textContent = `
            /* .commented */
            .step { color: red; }
        `;
        const note = document.createElement('p');
        note.textContent = `.shown {}`;
        root.querySelector('.selected');
        el.className = '%s';
    };
    my $undefined = sub ($class) { [ undefined_classes( sprintf( $script, $class ), '.hidden { display: none; }' ) ] };
    is_deeply $undefined->('step'),      [],            'a class its own stylesheet defines is accepted';
    is_deeply $undefined->('hidden'),    [],            'so is one app.css defines';
    is_deeply $undefined->('nowhere'),   ['nowhere'],   'a class defined in neither place fails';
    is_deeply $undefined->('selected'),  ['selected'],  'a class named only in a querySelector call fails';
    is_deeply $undefined->('commented'), ['commented'], 'so does one only a comment in the stylesheet names';
    is_deeply $undefined->('shown'),     ['shown'],     'and one in the text of an element that is not a style';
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

subtest 'every template is in @MOVED' => sub {
    my %moved = map { $_ => 1 } @MOVED;
    my @missing = grep { !$moved{$_} } sort grep {/\.ep\z/} path('templates')->list_tree->map('to_string')->each;
    is_deeply \@missing, [], 'none is missing' or diag join "\n", @missing;
};

subtest 'nor does the HTML of a platform web component use one' => sub {
    for my $file ( grep {/\.ep\z/} map { path($_)->list_tree->map('to_string')->each } qw( themes t/fixtures/themes ) ) {
        my @problems = moved_problems( $file, $classes );
        is_deeply \@problems, [], $file or diag join "\n", @problems;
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
