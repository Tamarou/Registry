#!/usr/bin/env perl
# ABOUTME: Controller tests for the tenant-storefront workflow, which lists session resources on sale.
# ABOUTME: Tests the price anyone can get, announced conditional prices, free seats, links into session-checkout and the registry landing.

BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;

use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers;
use Test::Registry::Fixtures;
use Test::Registry::Sessions qw(make_session session_offer);

use Registry::DAO qw(Workflow);
use Registry::DAO::Entitlement;
use Registry::DAO::FamilyMember;
use Registry::DAO::ProgramType;
use Registry::DAO::WaitlistEntry;
use Mojo::Home;
use YAML::XS qw(Load);

# Ensure demo payment mode
delete $ENV{STRIPE_SECRET_KEY};

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;

# Import all workflows from YAML
my @files = Mojo::Home->new->child('workflows')->list_tree->grep(qr/\.ya?ml$/)->each;
for my $file (@files) {
    next if Load($file->slurp)->{draft};
    Workflow->from_yaml($dao, $file->slurp);
}

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper(dao => sub { $dao });

# --- Test Data Setup ---

my $location = Test::Registry::Fixtures::create_location($db, {
    name         => 'Super Awesome Cool Pottery Studio',
    slug         => 'sacp-studio',
    address_info => { street => '930 Hoffner Ave', city => 'Orlando', state => 'FL' },
    metadata     => {},
});

my $program = Test::Registry::Fixtures::create_project($db, {
    name              => "Potter's Wheel Art Camp",
    notes             => 'FULL Day Camp | M-F | 9am-4pm | Grades K to 5',
    program_type_slug => 'summer-camp',
    metadata          => { age_range => { min => 5, max => 11 } },
});

# A session of three consecutive days starting $n days from now.
sub session_at ( $n, %o ) {
    return make_session($db,
        project_id  => $program->id,
        location_id => $location->id,
        days        => [ map { days_from_now( $n + $_ ) } 0 .. 2 ],
        %o,
    );
}

# Open: three offers cover it. $300 is the price anyone can get; an early bird
# at $250 and a sibling rate at $275 are cheaper but conditional.
my $open     = session_at( 30, name => 'Week 1 - Open', capacity => 12 );
my $standard = session_offer($db, $open, price_cents => 30000);
session_offer($db, $open, price_cents => 25000, conditions => [ { kind => 'before', at => '2099-01-01T00:00:00Z' } ]);
session_offer($db, $open, price_cents => 27500, conditions => [ { kind => 'family_holds_entitlement' } ]);

sub take_seat ( $session, $version ) {
    state $n = 0;
    Registry::DAO::Entitlement->grant($db, {
        holder_user_id   => Test::Registry::Fixtures::create_user($db, { username => 'sf_holder_' . ++$n })->id,
        offer_version_id => $version->id,
        payment_plan_id  => 'pay',
        starts_at        => '2020-01-01T00:00:00Z',
        resource_id      => $session->id,
        units            => 1,
    });
}
take_seat($open, $standard) for 1 .. 2;

# Full, with a waitlist queue.
my $full = session_at( 45, name => 'Week 3 - Full', capacity => 2,
    waitlist => { kind => 'queue', offer_hold_hours => 24 } );
take_seat($full, session_offer($db, $full, price_cents => 30000)) for 1 .. 2;

# A seat is free, but a child waits in line for it: it is owed to them, not the public.
my $owed = session_at( 55, name => 'Week 5 - Owed', capacity => 2,
    waitlist => { kind => 'queue', offer_hold_hours => 24 } );
session_offer($db, $owed, price_cents => 30000);
my $waiting_parent = Test::Registry::Fixtures::create_user($db, { username => 'sf_waiting_parent' });
Registry::DAO::WaitlistEntry->join($db, {
    resource_id      => $owed->id,
    family_member_id => Registry::DAO::FamilyMember->create($db, {
        family_id => $waiting_parent->id, child_name => 'Waiting Kid', birth_date => '2016-01-01' })->id,
    payer_user_id    => $waiting_parent->id,
});

# Full, with no waitlist.
my $closed_full = session_at( 57, name => 'Week 5b - Closed Full', capacity => 1 );
take_seat($closed_full, session_offer($db, $closed_full, price_cents => 30000));

# Only conditioned prices: no price anyone can get.
my $cond_only = session_at( 58, name => 'Week 5c - Early Birds Only', capacity => 12 );
session_offer($db, $cond_only, price_cents => 20000, conditions => [ { kind => 'before', at => '2099-01-01T00:00:00Z' } ]);

# Never listed: no published version, already started, and a draft program's.
session_at( 50, name => 'Week 4 - Unpriced', capacity => 12 );

my $started = session_at( -1, name => 'Week 0 - Started', capacity => 12 );
session_offer($db, $started, price_cents => 30000);

my $draft_program = Test::Registry::Fixtures::create_project($db, { name => 'Draft Pottery', status => 'draft' });
my $draft = make_session($db, project_id => $draft_program->id, name => 'Draft Session',
    days => [ days_from_now(60) ]);
session_offer($db, $draft, price_cents => 30000);

# The session's own entry on the page.
sub entry ($name) { $t->tx->res->dom->find('li')->first( sub { $_->all_text =~ /\Q$name\E/ } ) }

subtest 'GET / returns 200 with program listing' => sub {
    $t->get_ok('/tenant-storefront')
      ->status_is(200);

    $t->content_like(qr/Potter.*Wheel Art Camp/i, 'Program name visible');
    $t->content_like(qr/Super Awesome Cool Pottery Studio/, 'Location visible');
    $t->content_like(qr/Week 1 - Open/, 'The session is named');
    $t->content_unlike(qr/Internal Server Error/, 'No server error');
};

# Its description is not on this page, but the page reads the whole row.
subtest 'a program type described with an accent and a curly quote' => sub {
    Registry::DAO::ProgramType->find( $db, { slug => 'summer-camp' } )
        ->update( $db, { config => { description => "The child\x{2019}s café day" } } );
    $t->get_ok('/tenant-storefront')->status_is(200)->content_like(qr/Potter/);
};

subtest 'the from price is the cheapest unconditioned version' => sub {
    $t->get_ok('/tenant-storefront')->status_is(200)
      ->content_like(qr/From \$300/, 'the price anyone can get, though a $250 early bird exists')
      ->content_unlike(qr/\$250/, 'the early-bird price is not advertised')
      ->content_unlike(qr/\$275/, 'nor the sibling price');
};

subtest 'conditioned prices are announced' => sub {
    $t->get_ok('/tenant-storefront')->status_is(200)
      ->content_like(qr/Sibling and early-bird prices available/);
};

subtest 'a closed early bird is not announced' => sub {
    my $closed = session_at( 70, name => 'Week 6 - Closed Bird', capacity => 12 );
    session_offer($db, $closed, price_cents => 30000);
    session_offer($db, $closed, price_cents => 20000,
        conditions => [ { kind => 'before', at => '2020-01-01T00:00:00Z' } ]);

    $t->get_ok('/tenant-storefront')->status_is(200)
      ->content_unlike(qr/\$200/, 'the closed early-bird price is not advertised');
    my $card = entry('Week 6 - Closed Bird');
    ok $card, 'the session is listed';
    unlike $card->all_text, qr/prices available/, 'with nothing announced';
    like $card->all_text, qr/From \$300/, 'at the price anyone can get';
};

subtest 'free seats are the session resource' => sub {
    $t->get_ok('/tenant-storefront')->status_is(200);
    like entry('Week 1 - Open')->all_text, qr/10 spots left/, 'twelve seats, two taken';

    # A day's own room limit does not bound the session.
    $db->update('events', { capacity => 3 }, { session_resource_id => $open->id });
    $t->get_ok('/tenant-storefront')->status_is(200);
    like entry('Week 1 - Open')->all_text, qr/10 spots left/, 'a smaller room for a day does not change it';
};

subtest 'a full session with a waitlist queue offers the waitlist' => sub {
    $t->get_ok('/tenant-storefront')->status_is(200);
    like entry('Week 3 - Full')->all_text, qr/Join the waitlist/;
};

subtest 'a full session with a waitlist offers to join it' => sub {
    $t->get_ok('/tenant-storefront')->status_is(200);
    my $link = entry('Week 3 - Full')->at('a.landing-cta-button');
    ok $link, 'a way in';
    like $link->text, qr/Join the waitlist/, 'that says what it does';
    is $link->attr('href'), '/session-checkout', 'into the checkout, as Register does';
};

subtest 'a full session with no waitlist says full' => sub {
    $t->get_ok('/tenant-storefront')->status_is(200);
    my $card = entry('Week 5b - Closed Full');
    ok $card, 'the session is listed';
    # The session's name says Full too, so read the availability line itself.
    like $card->at('.landing-feature-availability')->all_text, qr/\A\s*Full\s*\z/, 'and says it is full';
    unlike $card->all_text, qr/waitlist|spots? left/, 'with no line to join';
    ok !$card->at('a.landing-cta-button'), 'and no way in';
};

subtest 'a session with only conditioned prices says so' => sub {
    $t->get_ok('/tenant-storefront')->status_is(200);
    my $card = entry('Week 5c - Early Birds Only');
    ok $card, 'the session is listed';
    unlike $card->all_text, qr/From \$/, 'with no from price';
    unlike $card->all_text, qr/\$200/, 'and no conditioned price advertised';
    like $card->at('.landing-feature-price')->text, qr/Early-bird prices available/, 'the price line says why';
    like $card->at('a.landing-cta-button')->text, qr/Register/, 'and Register stays';
};

subtest 'a malformed date filter is ignored' => sub {
    $t->get_ok('/tenant-storefront?date_from=soon&date_to=%27%3B--')->status_is(200)
      ->content_like(qr/Week 1 - Open/, 'the sessions are all listed');
};

subtest 'a session with no published version is not listed' => sub {
    $t->get_ok('/tenant-storefront')->status_is(200)
      ->content_unlike(qr/Week 4 - Unpriced/);
};

subtest 'a started session is not listed' => sub {
    $t->get_ok('/tenant-storefront')->status_is(200)
      ->content_unlike(qr/Week 0 - Started/);
};

subtest 'a seat owed to a waiting child is not shown free' => sub {
    $t->get_ok('/tenant-storefront')->status_is(200);
    my $entry = entry('Week 5 - Owed')->all_text;
    like $entry, qr/Join the waitlist/, 'the public is offered the line';
    unlike $entry, qr/spots? left/, 'not a free seat';
};

subtest 'an unpublished session is not listed' => sub {
    my $hidden = session_at( 70, name => 'Week 7 - Hidden', capacity => 12 );
    session_offer($db, $hidden, price_cents => 30000);
    $t->get_ok('/tenant-storefront')->status_is(200)->content_like(qr/Week 7 - Hidden/);
    $hidden->set_session_published($db, 0);
    $t->get_ok('/tenant-storefront')->status_is(200)->content_unlike(qr/Week 7 - Hidden/);
};

subtest 'a draft program is not listed' => sub {
    $t->get_ok('/tenant-storefront')->status_is(200)
      ->content_unlike(qr/Draft Pottery|Draft Session/);
};

subtest 'sessions link into session-checkout' => sub {
    $t->get_ok('/tenant-storefront')->status_is(200);
    ok entry('Week 1 - Open')->at('a[href="/session-checkout"]'), 'a link to /session-checkout';
    is $t->tx->res->dom->find('form[action*="callcc"]')->size, 0, 'and no callcc registration form';
};

subtest 'storefront uses design system classes not Tailwind' => sub {
    $t->get_ok('/tenant-storefront')
      ->status_is(200);

    $t->element_exists('.landing-page', 'Uses landing-page container')
      ->element_exists('.landing-features', 'Uses landing-features section')
      ->element_exists('.landing-cta-button', 'Uses landing-cta-button for CTA');

    $t->content_unlike(qr/class="[^"]*bg-white/, 'No Tailwind bg-white class')
      ->content_unlike(qr/class="[^"]*text-gray/, 'No Tailwind text-gray class');
};

# The filter bar submits GET to "/", and nothing ever pressed it: `index` did not
# pass the request's params to the step, so ProgramListing never saw `location` or
# `program_type`. The selects still marked the chosen option -- the template reads
# param() directly -- so the screen showed a location selected above a list that
# had not been narrowed at all.
subtest 'the filter bar actually filters' => sub {
    $t->get_ok('/tenant-storefront?location=' . $location->id)
      ->status_is(200)
      ->content_like(qr/Wheel Art Camp/,
          'filtering to the location the programme runs at keeps it');

    $t->get_ok('/tenant-storefront?program_type=summer-camp')
      ->status_is(200)
      ->content_like(qr/Wheel Art Camp/,
          'filtering to its programme type keeps it');

    $t->get_ok('/tenant-storefront?program_type=after-school')
      ->status_is(200)
      ->content_unlike(qr/Wheel Art Camp/,
          'filtering to another programme type drops it');

    my $from = days_from_now(40);
    $t->get_ok("/tenant-storefront?date_from=$from")->status_is(200)
      ->content_like(qr/Week 3 - Full/, 'a session that starts after date_from stays')
      ->content_unlike(qr/Week 1 - Open/, 'one that starts before it goes');

    my $to = days_from_now(35);
    $t->get_ok("/tenant-storefront?date_to=$to")->status_is(200)
      ->content_like(qr/Week 1 - Open/, 'a session that ends before date_to stays')
      ->content_unlike(qr/Week 3 - Full/, 'one that ends after it goes');
};

subtest 'no programs shows empty state message' => sub {
    $t->get_ok('/tenant-storefront?location=' . '0' x 8 . '-0000-0000-0000-' . '0' x 12)
      ->status_is(200)
      ->content_like(qr/No programs match your filters/,
          'a filter that matches nothing says so')
      ->content_like(qr/view all programs/,
          'and offers the way back');

    $t->get_ok('/tenant-storefront?date_from=2099-01-01')->status_is(200)
      ->content_like(qr/No programs match your filters/, 'a date filter that matches nothing says so too');

    $db->query(q{UPDATE projects SET status = 'draft'});

    $t->get_ok('/tenant-storefront')
      ->status_is(200)
      ->content_like(qr/Coming Soon/, 'an empty storefront says Coming Soon')
      ->content_like(qr/No programs currently available/,
          'and explains what that means')
      ->content_unlike(qr/Wheel Art Camp/,
          'and does not list the unpublished programme');

    $db->query(q{UPDATE projects SET status = 'published' WHERE name <> 'Draft Pottery'});
};

subtest 'the registry landing links to tenant signup' => sub {
    $t->get_ok('/registry-storefront')->status_is(200)
      ->content_like(qr/Your art deserves a real business/);
    my $dom = $t->tx->res->dom;
    ok $dom->at('a[href="/tenant-signup"]'), 'a Get Started link to /tenant-signup';
    is $dom->find('form[action*="callcc"]')->size, 0, 'and no callcc form';
    $t->content_unlike(qr/Wheel Art Camp|Week 1 - Open/, 'no session is listed');
};

# Without the workflow's name the address began with two slashes, which a browser takes for another site.
subtest 'a form sent to / leads to the storefront, on this site' => sub {
    $t->ua->max_redirects(0);
    $t->post_ok( '/' => { Host => 'localhost' } => form => {} )->status_is(302)
        ->header_like( Location => qr{\A/[^/]+/[0-9a-f-]{36}/[^/]+\z}, 'the run of a workflow that is named' );
};

done_testing;
