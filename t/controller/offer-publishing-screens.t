#!/usr/bin/env perl
# ABOUTME: The offer-publishing screens over HTTP: an admin walks them to the complete page.
# ABOUTME: Design-system classes only, no body swaps, escaped offer names, and no way in for staff or anonymous visitors.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use List::Util qw( uniq );
use Mojo::File qw( path );
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows join_tenant );
use Registry;
use Registry::DAO;
use Registry::DAO::Offer;
use Registry::DAO::OfferVersion;
use Registry::DAO::WorkflowRun;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $admin = Test::Registry::Fixtures::create_user( $dao,
    { username => 'offer_admin', name => 'Offer Admin', email => 'admin@offers.test', user_type => 'admin' } );
join_tenant( $dao, $admin, 'admin' );
my $staff = Test::Registry::Fixtures::create_user( $dao,
    { username => 'offer_staff', name => 'Offer Staff', email => 'staff@offers.test', user_type => 'staff' } );
join_tenant( $dao, $staff, 'staff' );

my $seats = Test::Registry::Fixtures::create_resource( $db,
    { name => 'Studio seats', kind => 'finite', capacity => 12 } );

# A client with its own session, signed in as $user (none for anonymous), so
# each subtest starts its own run.
sub client ( $user = undef ) {
    my $t = Test::Registry::Mojo->new('Registry');
    authenticate_as( $t, $user ) if $user;
    return $t;
}

# Starts a run as the payments page does: its "Publish an offer" form, then
# on to the run's first screen.
sub start_offer_run ($t) {
    $t->get_ok('/offer-publishing')->status_is(200);
    my $start = $t->tx->res->dom->find('form')->first( sub { ( $_->at('button') // return 0 )->text =~ /Publish an offer/ } );
    ok $start, 'the payments page offers "Publish an offer"' or return;
    $t->post_ok( $start->attr('action') => form => {} )->status_is(302);
    $t->get_ok( $t->tx->res->headers->location )->status_is(200);
}

# Every class a design-system template may use is defined in our CSS; a
# Tailwind-style utility is not, and renders as nothing.
my $css = join '', map { path( 'public/css', $_ )->slurp } qw( theme.css app.css );

sub check_screen ( $t, $screen ) {
    my $dom     = $t->tx->res->dom;
    my @classes = uniq map { split ' ', $_->attr('class') } $dom->find('#workflow-content [class]')->each;
    is_deeply [ grep { $css !~ /\.\Q$_\E(?![\w-])/ } @classes ], [],
        "$screen uses design-system classes only";
    unlike $t->tx->res->body, qr/hx-target\s*=\s*["']body/, "$screen does not swap the body";
}

# Submits the page's form with %fields, each of which the form must offer,
# and follows the redirect to the next screen. Returns its URL.
sub submit_step ( $t, $screen, %fields ) {
    my $form = $t->tx->res->dom->at('#workflow-content form');
    ok $form, "$screen has a form" or return;
    ok $form->at(qq{[name="$_"]}), "$screen asks for $_" for sort keys %fields;
    $t->post_ok( $form->attr('action') => form => \%fields )->status_is(302);
    my $next = $t->tx->res->headers->location;
    $t->get_ok($next)->status_is(200);
    return $next;
}

my %BASICS = ( resource_id => $seats->id, offer_name => 'Life drawing' );
my %PRICE  = ( price_cents => 4000, currency => 'USD', units_per_acceptance => 1, per_booking_cap => 2 );

subtest 'admin completes offer publishing over http' => sub {
    my $t = client($admin);
    start_offer_run($t);
    check_screen( $t, 'resource' );
    like submit_step( $t, 'resource', resource_mode => 'existing' ), qr{/offer-basics\z}, 'on to the offer';
    $t->content_like(qr/Studio seats/);
    check_screen( $t, 'offer-basics' );

    like submit_step( $t, 'offer-basics', %BASICS ), qr{/offer-price\z}, 'on to the price';
    check_screen( $t, 'offer-price' );
    like submit_step( $t, 'offer-price', %PRICE ), qr{/one-time-payment\z}, 'on to payment';
    check_screen( $t, 'one-time-payment' );
    like submit_step( $t, 'one-time-payment', one_time => 'offered' ), qr{/percentage-of-sales-payment\z},
        'on to the share of sales';
    check_screen( $t, 'percentage-of-sales-payment' );
    like submit_step( $t, 'percentage-of-sales-payment', percentage_of_sales => 'declined' ), qr{/refund-policy\z},
        'on to refunds';
    check_screen( $t, 'refund-policy' );
    like submit_step( $t, 'refund-policy', refund => 'none' ), qr{/change-policy\z}, 'on to changes';
    check_screen( $t, 'change-policy' );
    like submit_step( $t, 'change-policy', change => 'none' ), qr{/use-policy\z}, 'on to use';
    check_screen( $t, 'use-policy' );
    like submit_step( $t, 'use-policy', use => 'optional_attendance' ), qr{/expiry-policy\z}, 'on to expiry';
    check_screen( $t, 'expiry-policy' );
    like submit_step( $t, 'expiry-policy', expiry => 'never' ), qr{/publish\z}, 'on to publish';
    check_screen( $t, 'publish' );
    $t->content_like(qr/Life drawing/)->content_like(qr/\$40/);
    my %reviewed = map { $_->text => $_->next->all_text } $t->tx->res->dom->find('#workflow-content dt')->each;
    is_deeply [ @reviewed{ 'Refund policy', 'Change policy', 'Use policy', 'Expiry policy' } ],
        [ 'None: all sales are final', 'None', 'Optional attendance', 'Never' ], 'the review shows every chosen policy by name before publishing';

    like submit_step( $t, 'publish', action => 'publish' ), qr{/complete\z},
        'publishing lands on the complete page';
    check_screen( $t, 'complete' );
    $t->content_like(qr/Life drawing/);

    my $published = $db->query( q{
        SELECT count(*) FROM offer_versions v JOIN offers o ON o.id = v.offer_id
         WHERE o.name = 'Life drawing' AND v.resource_id = ? AND v.published_at IS NOT NULL
    }, $seats->id )->array->[0];
    is $published, 1, 'one offer version is published for the resource';
};

subtest 'the review shows the percentage plan, policy names and the change fee in plain words' => sub {
    my $class = $db->insert( 'projects', { name => 'Figure class', slug => 'figure-class' }, { returning => 'id' } )->hash->{id};
    my $t = client($admin);
    start_offer_run($t);
    submit_step( $t, 'resource', resource_mode => 'class', class_project_id => $class );
    submit_step( $t, 'offer-basics', offer_name => 'Figure nights' );
    submit_step( $t, 'offer-price', %PRICE );
    submit_step( $t, 'one-time-payment', one_time => 'declined' );
    submit_step( $t, 'percentage-of-sales-payment', percentage_of_sales => 'offered', rate_percent => '2.5' );
    submit_step( $t, 'refund-policy', refund => 'keep_fee_with_admin_exception' );
    submit_step( $t, 'change-policy', change => 'window', window_hours => 24, fee_cents => 1550, targets => 'same_offer' );
    submit_step( $t, 'use-policy', use => 'none' );
    like submit_step( $t, 'expiry-policy', expiry => 'end_of_occurrence' ), qr{/publish\z}, 'on to the review';
    check_screen( $t, 'publish' );
    my %reviewed = map { $_->text => $_->next->all_text } $t->tx->res->dom->find('#workflow-content dt')->each;
    is_deeply {
        %reviewed{ 'One-time payment', 'Percentage of sales', 'Refund policy', 'Change policy', 'Use policy', 'Expiry policy' }
    }, {
        'One-time payment'    => 'Not offered',
        'Percentage of sales' => 'Offered, at 2.5% of each sale',
        'Refund policy'       => 'Keep the fee, unless an administrator makes an exception',
        'Change policy'       => 'A change window, up to 24 hours before the start, for a fee of $15.50',
        'Use policy'          => 'None',
        'Expiry policy'       => 'At the end of the occurrence',
    }, 'every term in plain words';
};

# The page form's fields as a browser would submit them untouched: checked
# radios and checkboxes, and every other named input that carries a value.
sub prefilled ($t) {
    my %v;
    for my $in ( $t->tx->res->dom->find('#workflow-content form input[name]')->each ) {
        next if ( $in->attr('type') // '' ) =~ /\A(?:radio|checkbox)\z/ && !exists $in->attr->{checked};
        next if $in->attr('name') eq 'csrf_token';    # the test client sends its own
        my $value = $in->val;
        $v{ $in->attr('name') } = $value if defined $value && length $value;
    }
    return %v;
}

# The radios a screen checks when unanswered: what an unanswered approval,
# target or price difference is saved as.
my %DEFAULTS = (
    'refund-policy' => { approval => 'none' },
    'change-policy' => { targets => 'same_offer', price_difference => 'same_price_only', approval => 'none' },
);

subtest 'a new version pre-fills every payment and policy screen from the current version' => sub {
    my $class = $db->insert( 'projects', { name => 'Clay class', slug => 'clay-class' }, { returning => 'id' } )->hash->{id};
    my %v1 = (
        'one-time-payment'            => { one_time => 'offered' },
        'percentage-of-sales-payment' => { percentage_of_sales => 'offered', rate_percent => '2.5' },
        'refund-policy'               => { refund => 'full_until_cutoff', cutoff_hours => '36' },
        'change-policy'               => { change => 'window', window_hours => '48', fee_cents => '1550', targets => 'same_offer' },
        'use-policy'                  => { use => 'optional_attendance' },
        'expiry-policy'               => { expiry => 'end_of_occurrence' },
    );
    my @screens = qw( one-time-payment percentage-of-sales-payment refund-policy change-policy use-policy expiry-policy );

    my $t = client($admin);
    start_offer_run($t);
    submit_step( $t, 'resource', resource_mode => 'class', class_project_id => $class );
    submit_step( $t, 'offer-basics', offer_name => 'Clay nights' );
    submit_step( $t, 'offer-price', %PRICE );
    submit_step( $t, $_, $v1{$_}->%* ) for @screens;
    submit_step( $t, 'publish', action => 'publish' );
    my $offer = $db->query( q{SELECT id FROM offers WHERE name = 'Clay nights'} )->hash->{id};

    $t = client($admin);
    start_offer_run($t);
    submit_step( $t, 'resource', resource_mode => 'class', class_project_id => $class );
    submit_step( $t, 'offer-basics', offer_id => $offer );
    submit_step( $t, 'offer-price', prefilled($t) );
    for my $screen (@screens) {
        is_deeply { prefilled($t) }, { ( $DEFAULTS{$screen} // {} )->%*, $v1{$screen}->%* },
            "$screen is pre-filled with the current version's answer";
        submit_step( $t, $screen, prefilled($t) );
    }
    like submit_step( $t, 'publish', action => 'publish' ), qr{/complete\z}, 'the unchanged version publishes';

    my @versions = map { Registry::DAO::OfferVersion->find( $db, { offer_id => $offer, version => $_ } ) } 1, 2;
    ok $versions[1], 'a second version is published' or return;
    my $terms = sub ($v) {
        return {
            ( map { $_ => $v->$_ } qw( price_cents currency units_per_acceptance per_booking_cap ) ),
            policies => $v->policies,
            plans    => [ sort map { "$_->{kind}:" . ( $_->{fraction} // '' ) } $v->payment_plans($db)->@* ],
        };
    };
    is_deeply $terms->( $versions[1] ), $terms->( $versions[0] ), 'with the same terms as the version it supersedes';
};

# An offer on Solo v1's terms, which has every policy and declines one-time
# payment; the seeded email sending has only refund and expiry policies and
# declines a share of sales. Not Solo itself: its current version buys a set, which
# offer-publishing cannot version (offer-basics sells one resource).
my $solo = Registry::DAO::Offer->create( $db, { name => 'Solo terms' } )->draft( $db, {
    resource_id   => '00000000-0000-0000-0001-000000000001',
    ( map { $_ => Registry::DAO::OfferVersion->find( $db, { id => '00000000-0000-0000-0003-000000000001' } )->$_ }
        qw( price_cents units_per_acceptance per_booking_cap policies ) ),
    payment_plans => [ { id => 'revenue_share', kind => 'percentage_of_sales', fraction => 0.025 } ],
} )->publish($db)->offer_id;
my $email = $db->query( 'SELECT id FROM offers WHERE name = ?', 'Platform email sending' )->hash->{id};
# The resource each sells: a new version of an offer sells what it does.
my ( $solo_sells, $email_sells ) = map {
    $db->query( 'SELECT resource_id FROM offer_versions WHERE offer_id = ? AND published_at IS NOT NULL AND superseded_at IS NULL', $_ )
        ->hash->{resource_id}
} $solo, $email;
my %SOLO = (
    'offer-price'                 => { price_cents => '0', currency => 'USD', units_per_acceptance => '1', per_booking_cap => '1' },
    'one-time-payment'            => { one_time => 'declined' },
    'percentage-of-sales-payment' => { percentage_of_sales => 'offered', rate_percent => '2.5' },
    'refund-policy'               => { refund => 'keep_fee_with_admin_exception' },
    'change-policy'               => { change => 'none', targets => 'same_offer' },
    'use-policy'                  => { use => 'none' },
    'expiry-policy'               => { expiry => 'never' },
);
my @TERM_SCREENS = qw( offer-price one-time-payment percentage-of-sales-payment
    refund-policy change-policy use-policy expiry-policy );

# From the price screen, walks every term screen checking it shows
# $expect->{$screen} over the radios a screen checks by default (blank
# otherwise); a blank screen is answered from %SOLO to move on.
sub walk_terms ( $t, $expect ) {
    for my $screen (@TERM_SCREENS) {
        is_deeply { prefilled($t) }, { ( $DEFAULTS{$screen} // {} )->%*, ( $expect->{$screen} // {} )->%* },
            "$screen shows the expected answer";
        submit_step( $t, $screen, %{ $SOLO{$screen} }, %{ $expect->{$screen} // {} } );
    }
}

# Answers offer-basics again on $t's run, then opens the price screen. The
# screens only accept the run's next step, so this goes through the run itself.
sub answer_basics_again ( $t, %fields ) {
    my ($run_id) = $t->tx->req->url->path->to_string =~ m{/offer-publishing/([^/]+)/};
    my $run      = Registry::DAO::WorkflowRun->find( $db, { id => $run_id } );
    my $step     = $dao->find( Workflow => { slug => 'offer-publishing' } )->get_step( $db, { slug => 'offer-basics' } );
    ok !$run->process( $db, $step, \%fields )->{errors}, 'offer-basics is answered again';
    $t->get_ok("/offer-publishing/$run_id/offer-price")->status_is(200);
}

subtest 'choosing another offer replaces every copied term, clearing those it lacks' => sub {
    my $t = client($admin);
    start_offer_run($t);
    submit_step( $t, 'resource', resource_mode => 'existing' );
    submit_step( $t, 'offer-basics', resource_id => $solo_sells, offer_id => $solo );
    walk_terms( $t, \%SOLO );

    answer_basics_again( $t, resource_id => $email_sells, offer_id => $email );
    walk_terms( $t, {
        'offer-price'                 => $SOLO{'offer-price'},
        'one-time-payment'            => { one_time => 'offered' },
        'percentage-of-sales-payment' => { percentage_of_sales => 'declined' },
        'refund-policy'               => { refund => 'none' },
        'expiry-policy'               => { expiry => 'never' },
    } );
};

subtest 'choosing a new offer after a version clears every copied term' => sub {
    my $t = client($admin);
    start_offer_run($t);
    submit_step( $t, 'resource', resource_mode => 'existing' );
    submit_step( $t, 'offer-basics', resource_id => $solo_sells, offer_id => $solo );
    walk_terms( $t, \%SOLO );

    answer_basics_again( $t, %BASICS, offer_id => '' );
    walk_terms( $t, { 'offer-price' => { currency => 'USD', units_per_acceptance => '1', per_booking_cap => '1' } } );
};

subtest 'offer name is escaped' => sub {
    my $t    = client($admin);
    my $name = '<script>alert("offer")</script>';
    start_offer_run($t);
    submit_step( $t, 'resource', resource_mode => 'existing' );
    submit_step( $t, 'offer-basics', %BASICS, offer_name => $name );
    submit_step( $t, 'offer-price', %PRICE );
    submit_step( $t, 'one-time-payment', one_time => 'offered' );
    submit_step( $t, 'percentage-of-sales-payment', percentage_of_sales => 'declined' );
    submit_step( $t, 'refund-policy', refund => 'none' );
    submit_step( $t, 'change-policy', change => 'none' );
    submit_step( $t, 'use-policy', use => 'none' );
    submit_step( $t, 'expiry-policy', expiry => 'never' );
    $t->content_unlike(qr/<script>alert/)->content_like(qr/&lt;script&gt;alert/, 'escaped on the publish page');
    submit_step( $t, 'publish', action => 'publish' );
    $t->content_unlike(qr/<script>alert/)->content_like(qr/&lt;script&gt;alert/, 'and on the complete page');
};

subtest 'staff post to an admins offer run refused' => sub {
    my $t = client($admin);
    start_offer_run($t);
    submit_step( $t, 'resource', resource_mode => 'existing' );
    my $price_url = submit_step( $t, 'offer-basics', %BASICS );
    my ($run_id)  = $price_url =~ m{/offer-publishing/([^/]+)/offer-price};
    my $before    = $db->query( 'SELECT data, latest_step_id FROM workflow_runs WHERE id = ?', $run_id )->hash;

    my $s = client($staff);
    $s->get_ok('/offer-publishing')->status_is(403, 'staff are refused at the route');
    $s->post_ok( $price_url => form => \%PRICE )->status_is(403, 'and a POST to a later step of an admin\'s run');
    $s->element_exists_not( '[data-refusal="session"]', 'refused for the role, not for a missing token' );
    is_deeply $db->query( 'SELECT data, latest_step_id FROM workflow_runs WHERE id = ?', $run_id )->hash,
        $before, 'the run is unchanged';
};

subtest 'anonymous request creates no offer run' => sub {
    my $runs = sub {
        $db->query( q{SELECT count(*) FROM workflow_runs r JOIN workflows w ON w.id = r.workflow_id
                       WHERE w.slug = 'offer-publishing'} )->array->[0];
    };
    my $before = $runs->();
    my $t      = client();
    $t->get_ok('/offer-publishing')->status_is(302)->header_is( Location => '/auth/login',
        'an anonymous GET is sent to log in' );
    $t->post_ok( '/offer-publishing' => form => {} )->status_is(302)->header_is( Location => '/auth/login',
        'and so is an anonymous POST' );
    is $runs->(), $before, 'and no run is created';
};

subtest 'every offer-publishing template starts with its ABOUTME header' => sub {
    for my $file ( path('templates/offer-publishing')->list->grep(qr/\.html\.ep\z/)->each ) {
        my @head = ( split /\n/, $file->slurp, 3 )[ 0, 1 ];
        is scalar( grep { /\A%# ABOUTME: \S/ } @head ), 2, $file->basename . ' starts with two %# ABOUTME: lines';
    }
};

done_testing;
