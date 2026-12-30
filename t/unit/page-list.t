#!/usr/bin/env perl
# ABOUTME: The exact list of pages: each file under templates/ is Registry's own or not yet
# ABOUTME: converted to Markdown, and a converted page (themes/) has no Perl template left.
use 5.42.0;
use warnings;
use Test::More;
use Mojo::File qw( path );

# Registry's own pages and pieces, by reason. A page is never here just because
# it is hard to convert.
my @OWN = (
    [ 'Layouts and brand: the frame every page stands in' => qw(
        layouts/_menu layouts/app layouts/workflow brand/_head brand/_mark
    ) ],
    [ 'Error pages: they must show when other things are broken' => qw(
        not_found exception exception.production workflow-not-included saved-before errors/forbidden
        errors/_home_link errors/_session_ended errors/session_ended
    ) ],
    [ 'Shared pieces that are not pages' => qw(
        offer-publishing/_changed
        admin/domains/_row admin-dashboard/_bulk_allowance admin-dashboard/_not_loaded entitlement-change/_another_place entitlement-change/_errors entitlement-change/_outcome
        entitlement-decision/_change entitlement-decision/_errors entitlement-refund/_errors in-studio-booking/_errors
        tenant-signup/_landing
    ) ],
    [ "The platform's back office" => qw(
        platform-dashboard/index platform-fee-refund-exception/apply
        platform-fee-refund-exception/complete platform-fee-refund-exception/confirm
        platform-fee-refund-exception/find-payment platform-revenue/index platform-runbook/index
        platform-settings/index platform-tenants/index platform-usage/index
    ) ],
    [ 'The page editor: a bad edit must not lock an admin out' => qw(
        page-editor/_attention page-editor/_closed page-editor/_edit page-editor/_list page-editor/pages
        page-editor/ended page-editor/preview
        page-editor/_errors page-editor/_hints page-editor/_history page-editor/_make_own
    ) ],
    [ 'The terms people agreed to: the text is tied to a version' => qw(
        terms
    ) ],
    [ 'Where an app asks for permission' => qw(
        oauth/consent oauth/error
    ) ],
);

# Pages still to be written in Markdown. This list may only shrink, and the
# number is its length.
my $MOST_LEFT = 134;
my @NOT_YET = qw(
    admin-dashboard/dashboard-overview
    admin-dashboard/edit_session
    admin-dashboard/messages
    admin-dashboard/outstanding_instalments
    admin-dashboard/pending_requests
    admin-dashboard/program_overview
    admin-dashboard/recent_notifications
    admin-dashboard/todays_events
    admin-dashboard/waitlist_management
    admin/brand/index
    admin/connections/index
    admin/domains/dns_instructions
    admin/domains/index
    admin/messaging/index
    auth/login
    auth/magic-link-confirm
    auth/magic-link-error
    auth/magic-link-sent
    auth/register-passkey
    auth/verify-email
    entitlement-change/await-approval
    entitlement-change/choose-destination
    entitlement-change/choose-target
    entitlement-change/complete-change
    entitlement-change/decide
    entitlement-change/done
    entitlement-change/hold-target
    entitlement-change/pay
    entitlement-decision/decide
    entitlement-decision/done
    entitlement-refund/apply
    entitlement-refund/await-approval
    entitlement-refund/choose
    entitlement-refund/decide
    entitlement-refund/done
    entitlement-stripe-move/apply-refund
    in-studio-booking/account
    in-studio-booking/complete
    in-studio-booking/done
    in-studio-booking/hold
    in-studio-booking/occurrence
    in-studio-booking/offer
    in-studio-booking/payment
    in-studio-class-setup/change-policy
    in-studio-class-setup/class
    in-studio-class-setup/complete
    in-studio-class-setup/expiry-policy
    in-studio-class-setup/offer-basics
    in-studio-class-setup/offer-price
    in-studio-class-setup/one-time-payment
    in-studio-class-setup/publish
    in-studio-class-setup/refund-policy
    in-studio-class-setup/use-policy
    in-studio-day-view/day
    in-studio-schedule/complete
    in-studio-schedule/schedule
    location-management/complete
    location-management/list-or-create
    location-management/select-contact
    locations/show
    makeup-booking/credit
    makeup-booking/done
    makeup-booking/occurrence
    messages/compose
    messages/parent_inbox
    messages/show
    offer-publishing/change-policy
    offer-publishing/complete
    offer-publishing/expiry-policy
    offer-publishing/index
    offer-publishing/offer-basics
    offer-publishing/offer-price
    offer-publishing/one-time-payment
    offer-publishing/percentage-of-sales-payment
    offer-publishing/publish
    offer-publishing/refund-policy
    offer-publishing/resource
    offer-publishing/use-policy
    parent_dashboard/bookings
    parent_dashboard/messages
    parent_dashboard/recent_attendance
    parent_dashboard/upcoming_events
    program-creation/complete
    program-creation/curriculum-details
    program-creation/program-type-selection
    program-creation/requirements-and-patterns
    program-creation/review-and-create
    program-location-assignment/choose-locations
    program-location-assignment/complete
    program-location-assignment/configure-location
    program-location-assignment/generate-events
    program-location-assignment/select-program
    program-setup/overview
    program-type-management/complete
    program-type-management/list-or-create
    program-type-management/type-details
    registry-storefront/landing
    session-checkout/account
    session-checkout/cart
    session-checkout/children
    session-checkout/complete
    session-checkout/done
    session-checkout/hold
    session-checkout/payment
    session-setup/change-policy
    session-setup/complete
    session-setup/conditions
    session-setup/expiry-policy
    session-setup/instalment-payment
    session-setup/missed-payment-policy
    session-setup/offer-basics
    session-setup/offer-price
    session-setup/one-time-payment
    session-setup/program
    session-setup/publish
    session-setup/refund-policy
    session-setup/sessions
    session-setup/use-policy
    teacher/attendance
    tenant-signup/complete
    tenant-signup/index
    tenant-signup/landing
    tenant-signup/profile
    tenant-signup/review
    tenant-signup/users
    user-creation/complete
    user-creation/index
    user-creation/info
    waitlist/expired
    waitlist/offer
    waitlist/parent_status
    workflow-creation/complete
    workflow-creation/info
    workflow-creation/landing
);

# Hidden files (.DS_Store, an editor's swap file) are left out, as Mojolicious
# leaves them out. A link to a directory is not walked, so it counts as a file,
# and as one that is in no list.
my @files = path('templates')->list_tree({ dir => 1 })->grep(sub { -l || !-d })
    ->map(sub { $_->to_rel('templates')->to_string })->each;

# Converted pages are found on disk: the Markdown of the highest-numbered theme.
my ($newest) = sort { $b->basename <=> $a->basename } path('themes')->list({ dir => 1 })
    ->grep(sub { -d && $_->basename =~ /\A[0-9]+\z/ })->each;
my $pages = $newest && $newest->child('pages');
my @converted = $pages
    ? $pages->list_tree->map(sub { $_->to_rel($pages)->to_string })->grep(qr/\.md\z/)
        ->map(sub { s/\.md\z//r })->each
    : ();

# All the offenders, so that a failure names each one.
sub names (@names) { join "\n", sort @names }

# Room for a page that is not in the list: a new one could take it unseen.
sub spare_places ($most, @left) { $most - @left }

# The converted names that still have a file, or a place in a list.
sub with_perl ($converted, @paths) {
    my %perl = map { $_ => 1 } @paths;
    return grep { $perl{"$_.html.ep"} } @$converted;
}

# How often each file is listed.
my %times;
$times{"$_.html.ep"}++ for @NOT_YET, map { my (undef, @names) = @$_; @names } @OWN;

subtest 'every template is in one list' => sub {

    is names(grep { !$times{$_} } @files), '',
        'every file under templates/ is in a list (write a new page in Markdown)';
    is names(grep { $times{$_} > 1 } keys %times), '', 'none is listed twice';
    is names(grep { !-f "templates/$_" } keys %times), '', 'every name in a list has its file';
};

subtest 'the list of what is left only shrinks' => sub {
    cmp_ok scalar @NOT_YET, '<=', $MOST_LEFT,
        'no page was added (write a new page in Markdown; lower the number when one leaves)';
};

subtest 'a spare place in the list is found' => sub {
    is spare_places(3, qw( a b )), 1, 'the comparison finds one';
    is spare_places($MOST_LEFT, @NOT_YET), 0,
        'the number is the length of the list (lower it when a page leaves the list)';
};

subtest 'a converted page has no Perl template' => sub {
    is names(with_perl([qw( a/listed a/on-disk a/gone )], 'a/listed.html.ep', 'a/on-disk.html.ep')),
        "a/listed\na/on-disk", 'the comparison finds each one';
    is names(with_perl(\@converted, @files, keys %times)), '',
        'none has a file under templates/ or a place in a list';
};

done_testing;
