#!/usr/bin/env perl
# ABOUTME: Going back to an earlier step of a workflow and answering it again: the answer counts where the steps since only kept answers.
# ABOUTME: Where one of them did something already, nothing is changed, and the page says so. A double click says nothing.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Mojo::JSON ();
use Test::More;
use Test::Registry::Conversation;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows join_tenant );
use Test::Registry::Offers  qw( offer_terms );
use Registry::DAO;
use Registry::DAO::Offer;
use Registry::DAO::Project;
use Registry::DAO::Resource;
use Registry::DAO::WorkflowRun;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
local $ENV{REGISTRY_BASE_DOMAINS}        = 'localhost';
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
import_all_workflows($dao);

my $admin = $dao->create( User => { username => 'back_admin', name => 'Back Admin', email => 'back@admin.test', user_type => 'admin' } );
join_tenant( $dao, $admin );
my $room = Test::Registry::Fixtures::create_location( $db, { name => 'Kiln room', slug => 'kiln-room', time_zone => 'America/New_York' } );

my $NOTICE = '#workflow-content [role="status"].alert-warning';

sub browser ( $user = undef ) {
    my $t = Test::Registry::Mojo->new('Registry');
    authenticate_as( $t, $user ) if $user;
    return $t;
}

# Sends the answers for $step of $run, and gives the slug of the step that the browser is led to.
sub answer ( $t, $run, $step, %answers ) {
    my $slug = $run->workflow($db)->slug;
    $t->post_ok( "/$slug/${\ $run->id }/$step" => form => \%answers )->status_is(302);
    my $to = $t->tx->res->headers->location;
    $t->get_ok($to)->status_is(200);
    return $to =~ s{.*/}{}r;
}
sub now_of ($run) { return Registry::DAO::WorkflowRun->find( $db, { id => $run->id } ) }

my %TEXTS = ( name => 'Clay Club', description => 'Pots and bowls' );
my %AGES  = ( min_age => 6, max_age => 10, duration_weeks => 6, sessions_per_week => 1, session_duration_minutes => 90, default_start_time => '15:30' );

# A run of program-creation that waits at its review.
sub at_review ($t) {
    $t->post_ok( '/program-creation' => form => {} )->status_is(302);
    my $run = $dao->find( Workflow => { slug => 'program-creation' } )->latest_run($db);
    my $type = $db->query('SELECT slug FROM program_types ORDER BY slug LIMIT 1')->array->[0];
    is answer( $t, $run, 'program-type-selection', program_type_slug => $type ), 'curriculum-details', 'the type is chosen';
    is answer( $t, $run, 'curriculum-details', %TEXTS ), 'requirements-and-patterns', 'the texts are given';
    is answer( $t, $run, 'requirements-and-patterns', %AGES ), 'review-and-create', 'and the ages';
    return $run;
}

subtest 'what is changed at an earlier step is what is made' => sub {
    my $t   = browser($admin);
    my $run = at_review($t);
    is answer( $t, $run, 'requirements-and-patterns', %AGES, min_age => 7, max_age => 11 ), 'review-and-create', 'the step before is answered again';
    is_deeply [ now_of($run)->data->{requirements}->@{qw( min_age max_age )} ], [ 7, 11 ], 'and that counts';
    $t->element_exists_not( $NOTICE, 'there is nothing to say' );

    $t->get_ok( "/program-creation/${\ $run->id }/program-type-selection" )->element_exists( 'input[name="program_type_slug"][checked]', 'the type is chosen on its page' );
    is answer( $t, $run, 'curriculum-details', %TEXTS, name => 'Clay Crew' ), 'requirements-and-patterns', 'from further back the way leads through the steps after it';
    $t->element_exists( 'input[name="min_age"][value="7"]', 'which have what was answered' );
    is answer( $t, $run, 'requirements-and-patterns', %AGES, min_age => 7, max_age => 11 ), 'review-and-create', 'up to the review';
    $t->post_ok( "/program-creation/${\ $run->id }/review-and-create" => form => { confirm => 1 } );
    ok $dao->find( Project => { name => 'Clay Crew' } ), 'the program has the new name';
    ok !$dao->find( Project => { name => 'Clay Club' } ), 'and there is none of the old';
};

subtest 'an earlier step that refuses leaves all as it was' => sub {
    my $t   = browser($admin);
    my $run = at_review($t);
    $t->post_ok( "/program-creation/${\ $run->id }/requirements-and-patterns" => form => { %AGES, min_age => 12 } )->status_is(200);
    $t->content_like( qr/Minimum age cannot be greater/, 'it says why' )->element_exists( 'input[name="min_age"][value="12"]', 'with what was typed' );
    is now_of($run)->data->{requirements}{min_age}, 6, 'what was stored stays';
    is now_of($run)->next_step($db)->slug, 'review-and-create', 'and so does the run';
};

subtest 'whoever goes back to choose another class books that one' => sub {
    my %seats;
    for my $name (qw( Wheel Glazing )) {
        my $class = Registry::DAO::Project->create( $db, { name => $name, seats_per_occurrence => 6, metadata => { location_id => $room->id } } );
        my $event = $db->query( q{INSERT INTO events (project_id, location_id, teacher_id, time, duration, capacity, status)
            VALUES (?, ?, ?, now() + interval '7 days', 90, 6, 'published') RETURNING id}, $class->id, $room->id, $admin->id )->array->[0];
        $seats{$name} = Registry::DAO::Resource->for_occurrence( $db, $event );
        Registry::DAO::Offer->create( $db, { name => "$name seat" } )->draft( $db, offer_terms( undef, class_project_id => $class->id, price_cents => 4500 ) )->publish($db);
    }
    my $t = browser();
    $t->get_ok('/in-studio-booking')->status_is(200);
    my $first = $t->tx->res->dom->at('#workflow-content form')->attr('action');
    my ($id)  = $first =~ m{([0-9a-f-]{36})/occurrence\z};
    my $run   = Registry::DAO::WorkflowRun->find( $db, { id => $id } );
    is answer( $t, $run, 'occurrence', occurrence_id => $seats{Wheel}->id ), 'offer', 'one class is chosen';
    $t->content_like(qr/Wheel seat/);
    is answer( $t, $run, 'occurrence', occurrence_id => $seats{Glazing}->id ), 'offer', 'and then another';
    $t->content_like( qr/Glazing seat/, 'its offers are shown' )->content_unlike( qr/Wheel seat/, 'and not those of the first' );
    is now_of($run)->data->{booking_occurrence_id}, $seats{Glazing}->id, 'and it is the one of the booking';
};

subtest 'a step that made something is not answered again, and that is said' => sub {
    my $t = browser($admin);
    $t->post_ok( '/session-setup' => form => {} )->status_is(302);
    my $run   = $dao->find( Workflow => { slug => 'session-setup' } )->latest_run($db);
    my %camp  = ( program_mode => 'create', program_name => 'Camp', location_id => $room->id );
    is answer( $t, $run, 'program', %camp ), 'sessions', 'a program is made';
    my $before = now_of($run)->data;

    is answer( $t, $run, 'program', %camp ), 'sessions', 'a double click leads on';
    $t->element_exists_not( $NOTICE, 'and says nothing, because nothing was lost' );

    $db->query( q{UPDATE workflow_run_steps SET processed_at = processed_at - interval '1 minute' WHERE run_id = ?}, $run->id );
    is answer( $t, $run, 'program', %camp, program_name => 'Day camp' ), 'sessions', 'later it leads to where the run is';
    $t->text_like( "$NOTICE p", qr/was not changed/, 'and says that nothing was changed' );
    is_deeply now_of($run)->data, $before, 'as it was not';
    ok !$dao->find( Project => { name => 'Day camp' } ), 'nor was anything made';
    $t->get_ok( "/session-setup/${\ $run->id }/sessions" )->element_exists_not( $NOTICE, 'it is said once' );
};

# The form on the page that $t shows, as a browser would send it untouched.
sub form_of ($t) {
    my %sent;
    for my $input ( $t->tx->res->dom->at('#workflow-content form')->find('input, select, textarea')->each ) {
        my $type = $input->{type} // '';
        next if $type eq 'submit' || $type =~ /\A(?:radio|checkbox)\z/ && !exists $input->{checked};
        my $value = $input->val // '';
        $sent{ $input->{name} } = exists $sent{ $input->{name} } ? [ $sent{ $input->{name} }, $value ] : $value;
    }
    delete $sent{csrf_token};
    return %sent;
}

subtest 'another program takes nothing of the first, and the rest is as it was answered' => sub {
    my ( $typed, $plain ) = map { Registry::DAO::Project->create( $db, { name => $_, metadata => {} } ) } 'Typed', 'Plain';
    my $config = { standard_times => { monday => '15:00' } };
    $db->query( q{INSERT INTO program_types (slug, name, config) VALUES ('back-type', 'Back type', ?::jsonb)}, Mojo::JSON::to_json($config) );
    $db->query( q{UPDATE projects SET program_type_slug = 'back-type' WHERE id = ?}, $typed->id );

    my $t = browser($admin);
    $t->post_ok( '/program-location-assignment' => form => {} )->status_is(302);
    my $run = $dao->find( Workflow => { slug => 'program-location-assignment' } )->latest_run($db);
    is answer( $t, $run, 'select-program', project_id => $typed->id ), 'choose-locations';
    is answer( $t, $run, 'choose-locations', location_ids => $room->id ), 'configure-location';
    my $id = $room->id;
    is answer( $t, $run, 'configure-location', "location_configs[$id][capacity]" => 7, "location_configs[$id][notes]" => 'Bring aprons' ), 'generate-events';
    is_deeply now_of($run)->data->{program_type_config}, $config, 'the program has the times of its type';

    $t->get_ok( "/program-location-assignment/${\ $run->id }/select-program" )->status_is(200)
        ->element_exists( sprintf( 'input[name="project_id"][value="%s"][checked]', $typed->id ), 'the program is chosen on its page' );
    is answer( $t, $run, 'select-program', project_id => $plain->id ), 'choose-locations', 'another is chosen';
    is now_of($run)->data->{program_type_config}, undef, 'which has no times';
    my %as_it_was = form_of($t);
    is $as_it_was{location_ids}, $id, 'the location is still chosen';
    is answer( $t, $run, 'choose-locations', %as_it_was ), 'configure-location';
    %as_it_was = form_of($t);
    is_deeply \%as_it_was, { "location_configs[$id][capacity]" => 7, "location_configs[$id][notes]" => 'Bring aprons' }, 'and its capacity and notes are there';
};

subtest 'an offer is of the class that its page showed' => sub {
    my %of;
    for my $name (qw( Kiln Raku )) {
        my $class = Registry::DAO::Project->create( $db, { name => $name, seats_per_occurrence => 6, metadata => { location_id => $room->id } } );
        $of{version} //= Registry::DAO::Offer->create( $db, { name => "$name seat" } )->draft( $db, offer_terms( undef, class_project_id => $class->id, price_cents => 4500 ) )->publish($db);
        $of{class}   //= $class;
        my $event = $db->query( q{INSERT INTO events (project_id, location_id, teacher_id, time, duration, capacity, status)
            VALUES (?, ?, ?, now() + ?::interval, 90, 6, 'published') RETURNING id}, $of{class}->id, $room->id, $admin->id, $name eq 'Kiln' ? '7 days' : '9 days' )->array->[0];
        $of{$name} = Registry::DAO::Resource->for_occurrence( $db, $event )->id;
    }
    my $t = browser();
    $t->get_ok('/in-studio-booking')->status_is(200);
    my ($id) = $t->tx->res->dom->at('#workflow-content form')->attr('action') =~ m{([0-9a-f-]{36})/occurrence\z};
    my $run  = Registry::DAO::WorkflowRun->find( $db, { id => $id } );
    is answer( $t, $run, 'occurrence', occurrence_id => $of{Kiln} ), 'offer', 'one day is chosen in one tab';
    my %first = ( form_of($t), offer_version_id => $of{version}->id, count => 1, agree_to_terms => 1 );
    is answer( $t, $run, 'occurrence', occurrence_id => $of{Raku} ), 'offer', 'and another day in a second';
    my %second = ( form_of($t), offer_version_id => $of{version}->id, count => 1, agree_to_terms => 1 );

    my $offers = "/in-studio-booking/$id/offer";
    $t->post_ok( $offers => form => \%first )->status_is(302);
    $t->get_ok( $t->tx->res->headers->location )->content_like( qr/Another class was chosen since you opened this page/, 'the first tab is told' );
    is now_of($run)->data->{booking_offer_version_id}, undef, 'and books nothing';
    $t->post_ok( $offers => form => \%second )->status_is(302);
    is now_of($run)->data->{booking_offer_version_id}, $of{version}->id, 'the second is taken';
};

subtest 'a price is published as it was changed on the way' => sub {
    my $c = Test::Registry::Conversation->new( dao => $dao );
    my $t = $c->browser('admin');
    my $T = $c->db;
    my @all = $c->program('Back week');
    my $at  = $c->talk( admin => $c->start( admin => 'session-setup' ), @all[ 0 .. $#all - 1 ] );
    is $at->{step}, 'publish', 'all is answered';
    my $post = sub ( $step, %answers ) {
        $t->post_ok( "/session-setup/$at->{run}/$step" => $c->host('admin') => form => \%answers )->status_is(302);
        $t->get_ok( $t->tx->res->headers->location => $c->host('admin') )->status_is(200);
        return $t->tx->req->url->path->parts->[-1];
    };
    my ($session) = $T->query(q{SELECT id FROM resources WHERE name = 'Back week'})->array->[0];
    my $to = $post->( 'offer-basics', offer_name => 'Early price', resource_ids => $session );
    is $to, 'offer-price', 'the offer has another name';
    while ( $to ne 'publish' ) {
        my %form = form_of($t);
        ok %form, "$to shows what was answered";
        $form{price_cents} = 25000 if $to eq 'offer-price';
        my $next = $post->( $to, %form );
        isnt $next, $to, 'and that is taken as it is' or return;
        $to = $next;
    }
    is $post->( 'refund-policy', refund => 'full_until_cutoff', cutoff_hours => 24 ), 'change-policy', 'from the review back to a rule';
    is $post->( $_->[0], form_of($t) ), $_->[1] for [ 'change-policy', 'use-policy' ], [ 'use-policy', 'expiry-policy' ], [ 'expiry-policy', 'publish' ];
    $t->post_ok( "/session-setup/$at->{run}/publish" => $c->host('admin') => form => { form_of($t) } );
    my $sold = $T->query( q{SELECT o.name, v.price_cents, v.policies->'refund'->>'kind' AS refund FROM offer_versions v JOIN offers o ON o.id = v.offer_id WHERE o.name = 'Early price'} )->hash;
    is_deeply $sold, { name => 'Early price', price_cents => 25000, refund => 'full_until_cutoff' }, 'and that is what is on sale';
};

subtest 'signup and people: a plain step, and a button alone' => sub {
    my $t = browser($admin);
    $t->post_ok( '/user-creation' => form => {} )->status_is(302);
    my $run = $dao->find( Workflow => { slug => 'user-creation' } )->latest_run($db);
    is answer( $t, $run, 'info', name => 'Ana', email => 'ana@back.test' ), 'complete';
    is answer( $t, $run, 'info', name => 'Anna', email => 'ana@back.test' ), 'complete', 'the details are answered again';
    is now_of($run)->data->{name}, 'Anna', 'and that counts';
    $db->query( q{UPDATE workflow_run_steps SET processed_at = processed_at - interval '1 minute' WHERE run_id = ?}, $run->id );
    answer( $t, $run, 'landing' );
    $t->element_exists_not( $NOTICE, 'a button without answers is nothing to miss' );
};

done_testing;
