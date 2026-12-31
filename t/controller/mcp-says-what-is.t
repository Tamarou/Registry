#!/usr/bin/env perl
# ABOUTME: What somebody reads who follows the guide and sets a program up in conversation: each page and each answer is true.
# ABOUTME: What is not published, not saved or in the past is said to be so, in the browser too.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use utf8;
use lib qw( lib t/lib );

use Test::More;
use Test::Registry::Conversation;
use Test::Registry::DB;

my $test_db = Test::Registry::DB->new;
$ENV{DB_URL} = $test_db->uri;
local $ENV{REGISTRY_BASE_DOMAINS}        = 'localhost';
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
my $c  = Test::Registry::Conversation->new( dao => $test_db->db );
my $db = $c->db;

subtest 'a price that is published is not on sale before its program is' => sub {
    my $told = $c->talk( admin => $c->start( admin => 'session-setup' ), $c->program('Truth week') );
    is $told->{step}, 'complete', 'the price is published';
    my $text = sub { return $c->status( admin => $told )->{text} };
    my $no   = q{Families cannot choose it yet: the program "Program 1" is not published. A person publishes it on the dashboard: under Program Overview, choose All, then Publish at that program.};
    my $yes  = q{The program "Program 1" is published, so families can choose this price, under its terms, for each session it covers that is published and has not begun.};
    my $pay  = 'Families can pay only once your Stripe account is ready. A person sets that up under Payments.';
    my $says = sub ( $what, @lines ) {
        my $page = $text->();
        $c->browser('admin')->get_ok( "/session-setup/$told->{run}/complete" => $c->host('admin') )->status_is(200)
            ->tap( sub { my $seen = $_->tx->res->dom->at('#workflow-content')->all_text =~ s/\s+/ /gr; like $seen, qr/\Q$_\E/, "$what, in the browser" for @lines } );
        like $page, qr/\Q$_\E/, $what for @lines;
        my %is = map { $_ => 1 } @lines;
        unlike $page, qr/\Q$_\E/, '... and not the other' for grep { !$is{$_} } $no, $yes, $pay;
    };
    $says->( 'a draft, and no Stripe', $no, $pay );
    my $id = $db->query(q{SELECT id FROM projects WHERE name = 'Program 1'})->array->[0];
    $c->browser('admin')->get_ok( '/admin/dashboard/program_overview?range=all' => $c->host('admin') )->status_is(200)->element_exists( qq{form.publish-toggle[hx-post="/admin/programs/$id/status"]}, 'the button is there' );
    $db->query( q{UPDATE projects SET status = 'published' WHERE id = ?}, $id );
    $says->( 'published, and no Stripe', $yes, $pay );
    $db->query(q{UPDATE registry.tenants SET stripe_connect_account_id = 'acct_talks', stripe_charges_enabled = true, stripe_details_submitted = true WHERE slug = 'talks'});
    $says->( 'published, and Stripe is ready', $yes );
    $db->query( q{UPDATE projects SET status = 'draft' WHERE id = ?}, $id );
    $says->( 'a draft, and Stripe is ready', $no );
    $db->query( q{UPDATE workflow_runs SET data = data - 'session_program' WHERE id = ?}, $told->{run} );
    like $text->(), qr/Families cannot choose it yet/, 'a run without its program still has a last page';
    $db->query(q{UPDATE registry.tenants SET stripe_connect_account_id = NULL WHERE slug = 'talks'});
};

subtest 'dates are told, and that they lie in the past' => sub {
    my $schedule = sub ( $class, $first, $last ) {
        return $c->submit( admin => $c->start( admin => 'in-studio-schedule' ), { class_project_id => $class, location_id => $c->hall->id, teacher_id => $c->who('admin')->{user}->id,
            weekdays => ['saturday'], start_time => '10:00', duration => 60, first_date => $first, last_date => $last } )->{text};
    };
    $c->talk( admin => $c->start( admin => 'in-studio-class-setup' ), { class_mode => 'create', class_name => 'Wheel', location_id => $c->hall->id, seats_per_occurrence => 6 } );
    my $wheel = $db->query(q{SELECT id FROM projects WHERE name = 'Wheel'})->array->[0];
    my $past  = 'Some of these dates are in the past.';
    my $text  = $schedule->( $wheel, '2026-01-09', '2026-01-30' );
    like $text, qr/^3 created \(2026-01-10 to 2026-01-24\); 0 already existed/m, 'a schedule says from when to when';
    like $text, qr/\Q$past\E/, 'and that it is over';
    $text = $schedule->( $wheel, '2099-01-09', '2099-01-10' );
    like $text, qr/^1 created \(2099-01-10\); 0/m, 'one date is said once';
    unlike $text, qr/in the past/, 'and one to come is not over';
    $text = $schedule->( $wheel, '2026-01-09', '2026-01-30' );
    like $text, qr/^0 created; 3 already existed/m, 'where none was made there is none to tell';

    my @all = $c->program( 'Old week', 'Next week' );
    $all[1]->@{qw( first_day last_day )} = qw( 2026-01-05 2026-01-09 );
    $all[2]->@{qw( first_day last_day )} = qw( 2099-06-01 2099-06-05 );
    $all[6] = { sibling => 'none', early_bird_until => '2026-01-02T00:00' };
    my $at = $c->talk( admin => $c->start( admin => 'session-setup' ), @all[ 0 .. 2 ] );
    like $at->{text}, qr/^- Old week: 2026-01-05 to 2026-01-09, .*no waitlist\. Some of these days are in the past\.$/m, 'the list of sessions says it of the one';
    like $at->{text}, qr/^- Next week: 2099-06-01 to 2099-06-05, .*no waitlist$/m, 'and not of the other';
    $at = $c->submit( admin => $at, $all[3] );
    my ($covers) = grep { $_->{name} eq 'resource_ids' } $at->{fields}->@*;
    like $covers->{choices}[0]{label}, qr/^Old week, 2026-01-05 to 2026-01-09 \(\d+ places\)$/, 'where sessions are chosen each has its days, as two may have one name';
    $at = $c->talk( admin => $at, @all[ 4 .. $#all - 1 ] );
    my $both = 'Old week, 2026-01-05 to 2026-01-09; Next week, 2099-06-01 to 2099-06-05';
    like $at->{text}, qr/^\Q$both\E$/m, 'the review names the sessions with their days';
    like $at->{text}, qr/^Only until 2026-01-02 00:00 in the location's time, which is in the past$/m, 'and says of an early-bird price that it is over';
    $at = $c->submit( admin => $at, {} );
    like $at->{text}, qr/^It covers \Q$both\E\.$/m, 'and so does the last page';

    @all = $c->program('Early week');
    $all[5] = { sibling => 'none', early_bird_until => '2099-01-02T00:00' };
    $at = $c->talk( admin => $c->start( admin => 'session-setup' ), @all[ 0 .. $#all - 1 ] );
    like $at->{text}, qr/^Refund policy\nNone: all sales are final$/m, 'the review says what it means that there is no refund';
    like $at->{text}, qr/^Only until 2099-01-02 00:00 in the location's time$/m, 'one that is not over is as it was';
};

subtest 'an earlier step that a later page corrects' => sub {
    my %attic = ( name => 'Attic', street_address => '1 Main St', city => 'Albany', state => 'NY', postal_code => '12207', capacity => 5, time_zone => 'America/New_York' );
    my $at    = $c->submit( admin => $c->start( admin => 'location-management' ), {}, option => 'Create New Location' );
    my $stop  = $c->submit( admin => $at, \%attic );
    is $stop->{step}, 'select-contact', 'the details are answered';
    my $link = "http://talks.localhost/location-management/$at->{run}/location-details";
    my $told = $c->submit( admin => $at, { capacity => 7 } );
    is_deeply $told->{errors}, [ 'Nothing was submitted: the run has passed the step "Details", and what was answered there cannot be changed from here. An earlier call may have given these answers already. '
        . "The person can still change it in Registry, before they answer the step \"Contact\": $link. Check with the person before you go on." ], 'it says how';
    is $told->{outcome}, 'stopped', 'and where the run stands';
    my $browser = $c->browser('admin');
    $browser->get_ok( $link =~ s{\Ahttp://[^/]+}{}r => $c->host('admin') )->status_is(200)->element_exists( 'input[name="capacity"][value="5"]', 'the link shows what was answered' );
    $browser->post_ok( $link =~ s{\Ahttp://[^/]+}{}r => $c->host('admin') => form => { %attic, capacity => 7 } )->status_is(302);
    is $db->query( q{SELECT data->'location_pending'->>'capacity' FROM workflow_runs WHERE id = ?}, $at->{run} )->array->[0], 7, 'and changes it';
};

subtest 'an earlier step that only kept its answers' => sub {
    my %texts = ( name => 'Clay Club', description => 'Pots' );
    my $type  = $db->query('SELECT slug FROM program_types ORDER BY slug LIMIT 1')->array->[0];
    my $first = $c->submit( admin => $c->start( admin => 'program-creation' ), { program_type_slug => $type } );
    my $at    = $c->submit( admin => $first, \%texts );
    is $at->{step}, 'requirements-and-patterns', 'the texts are given';
    my $told  = $c->submit( admin => $first, { %texts, name => 'Clay Crew' } );
    my $path  = "/program-creation/$at->{run}/curriculum-details";
    like $told->{errors}[0], qr{The person can still change it in Registry, before they answer the step .*: http://talks\.localhost\Q$path\E\.}, 'an app is told that the person can change it';
    my $name = sub { $db->query( q{SELECT data->'curriculum'->>'name' FROM workflow_runs WHERE id = ?}, $at->{run} )->array->[0] };
    is $name->(), 'Clay Club', 'and does not change it itself';
    $c->browser('admin')->post_ok( $path => $c->host('admin') => form => { %texts, name => 'Clay Crew' } )->status_is(302);
    is $name->(), 'Clay Crew', 'the person does';
    is $c->submit( admin => $c->status( admin => $at ), { min_age => 6, max_age => 10 } )->{step}, 'review-and-create', 'and the app goes on from there';
};

subtest 'a refusal keeps nothing' => sub {
    my $at   = $c->submit( admin => $c->start( admin => 'program-type-management' ), {}, option => 'Create New Program Type' );
    my $told = $c->submit( admin => $at, { name => 'Refused type', description => 'One afternoon', default_capacity => 0 } );
    is $told->{outcome}, 'refused', 'one answer does not do';
    my $shown = sub ($told) { return { map { $_->{name} => $_->{value} } $told->{fields}->@* } };
    is_deeply [ $shown->($_)->@{qw( name description )} ], [ '', '' ], 'and the others are not kept either' for $told, $c->status( admin => $at );
};

subtest 'the step that adds a person is called what its page is' => sub {
    my $stop = $c->submit( admin => $c->start( admin => 'user-creation' ), { name => 'Rae', email => 'rae@talks.test', user_type => 'staff' } );
    is_deeply [ $stop->@{qw( outcome label )} ], [ 'stopped', 'Check their details' ], 'which does not read as if it were done';
    $c->browser('admin')->get_ok( $stop->{link} =~ s{\Ahttp://[^/]+}{}r => $c->host('admin') )->text_is( h1 => 'Check their details' );
};

subtest 'nobody agrees to a page of which a part was left out' => sub {
    my @all = $c->program('Hidden week');
    my $offer = $all[3];
    my $name;
    $all[3] = sub { my %given = $offer->()->%*; $name = $given{offer_name}; return { %given, offer_name => $name . ' and more' x 2_400 } };
    my $at = $c->talk( admin => $c->start( admin => 'session-setup' ), @all[ 0 .. $#all - 1 ] );
    is $at->{step}, 'publish', 'the run waits to be published';
    unlike $at->{text}, qr/\$300/, 'the price is in the part that is left out';
    my $link = "http://talks.localhost/session-setup/$at->{run}/publish";
    is $at->{browser_only}, "This page is too long to be shown here whole, so the person answers this step in Registry: $link", 'which is said';
    ok !( grep { exists $at->{$_} } qw( fields options button ) ), 'and nothing is asked';
    my $told = $c->changes_nothing( 'publishing it all the same', sub { $c->submit( admin => $at, {} ) }, { 'registry.metering_events' => 1 } );
    is $told->{outcome}, 'refused', 'it is refused';
    is_deeply $told->{errors}, ["Nothing was submitted. $at->{browser_only}"], 'and says why, with the link';
    is $db->query( q{SELECT count(*) FROM offers WHERE name LIKE ?}, "$name%" )->array->[0], 0, 'no offer is there';
    $c->in_browser( admin => $at, { action => 'publish' } )->status_is( 302, 'the person can' );
};

done_testing;
