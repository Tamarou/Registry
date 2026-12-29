#!/usr/bin/env perl
# ABOUTME: Two admins assign programs at the same time over HTTP, and each page of program-location-assignment shows its own run.
# ABOUTME: The page of a form that was refused does too, and it offers as teachers only whom the step accepts.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as days_from_now import_all_workflows join_tenant );
use Test::Registry::Mojo;
use Registry;
use Registry::DAO::Project;
use Registry::DAO::Resource;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my %person = map {
    my ( $name, $type ) = @$_;
    my $user = Test::Registry::Fixtures::create_user( $dao, { username => "two_$name", name => "\u$name Person", email => "$name\@two.test", user_type => $type } );
    join_tenant( $dao, $user, $type );
    ( $name => $user );
} [ first => 'admin' ], [ second => 'admin' ], [ helper => 'staff' ], [ mother => 'parent' ];
my %project = map { $_ => Registry::DAO::Project->create( $db, { name => "$_ Club", status => 'published', metadata => {} } ) } qw( Kite Robot );
my %place   = map { $_ => Test::Registry::Fixtures::create_location( $db, { name => "$_ Hall", slug => lc "$_-hall" } ) } qw( Kite Robot );

# Somebody's browser, at the first page.
sub browser_of ($who) {
    my $t = Test::Registry::Mojo->new('Registry');
    authenticate_as( $t, $person{$who} );
    $t->get_ok('/program-location-assignment')->status_is(200);
    return $t;
}

# Sends the form of the page that $t has, and follows the redirect.
sub send_form ( $t, %fields ) {
    $t->post_ok( $t->tx->res->dom->at('#workflow-content form')->attr('action') => form => \%fields );
    $t->get_ok( $t->tx->res->headers->location ) if $t->tx->res->code == 302;
    $t->status_is(200);
}

# What each page before the last asks for, when $what is assigned.
sub answers ( $what, $page ) {
    my $id = $place{$what}->id;
    return {
        'select-program'     => { project_id => $project{$what}->id },
        'choose-locations'   => { location_ids => $id },
        'configure-location' => { "location_configs[$id][capacity]" => 9, "location_configs[$id][schedule][monday]" => '15:00' },
        'generate-events'    => { 'generation_params[start_date]' => days_from_now(7), 'generation_params[duration_weeks]' => 2, confirm_generation => 1 },
    }->{$page}->%*;
}
my @PAGES = qw( select-program choose-locations configure-location generate-events );
sub go_to ( $t, $what, $page ) {
    for my $before (@PAGES) {
        return if $before eq $page;
        send_form( $t, answers( $what, $before ) );
    }
}

sub words ($t) { return $t->tx->res->dom->at('#workflow-content')->all_text =~ s/\s+/ /gr }

subtest 'two admins each see their own run' => sub {
    my $first = browser_of('first');
    for my $at ( 1 .. $#PAGES ) {
        my $page = $PAGES[$at];
        send_form( $first, answers( Kite => $PAGES[ $at - 1 ] ) );
        go_to( browser_of('second'), Robot => $page );

        $first->get_ok( $first->tx->req->url->path->to_string )->status_is(200);
        like $first->tx->req->url->path, qr{/\Q$page\E\z}, "the first is at $page";
        my $words = words($first);
        like $words, qr/Kite Club/, "$page has their program";
        unlike $words, qr/Robot Club/, 'and not that of the other';
        next if $page eq 'choose-locations';    # it offers every place of the tenant
        like $words, qr/Kite Hall/, "$page has their place";
        unlike $first->tx->res->body, qr/Robot Hall|@{[ $place{Robot}->id ]}/, 'and nothing of the other, in a field or in words';
    }

    send_form( $first, answers( Kite => 'generate-events' ) );
    like words($first), qr/Kite Club: 1 session/, 'the first gets to the end';
    is scalar Registry::DAO::Resource->sessions_of( $db, $project{Robot}->id )->@*, 0, 'no session is made for the other program';
    is scalar Registry::DAO::Resource->sessions_of( $db, $project{Kite}->id )->@*, 1, 'and one for theirs';
    is_deeply $db->query( 'SELECT DISTINCT location_id, teacher_id FROM events WHERE project_id = ?', $project{Kite}->id )->hashes->to_array,
        [ { location_id => $place{Kite}->id, teacher_id => $person{first}->id } ], 'at their place, and they teach it';
};

subtest 'a refused form shows the run it was sent to' => sub {
    my $first = browser_of('first');
    go_to( $first, Kite => 'configure-location' );
    go_to( browser_of('second'), Robot => 'generate-events' );

    my $id = $place{Kite}->id;
    send_form( $first, "location_configs[$id][capacity]" => 0 );
    like words($first), qr/Capacity must be a whole number from 1 to 999999999 for location: Kite Hall/, 'a capacity of 0 is refused in words';
    $first->element_exists( qq{[name="location_configs[$id][capacity]"]}, 'with the field of its own place' );
    unlike $first->tx->res->body, qr/Robot/, 'and nothing of the other';

    send_form( $first, answers( Kite => 'configure-location' ) );
    send_form( $first, answers( Kite => 'generate-events' ), 'generation_params[start_date]' => 'soon' );
    like words($first), qr/Choose a start date and from 1 to 52 weeks/, 'a start that is no date is refused in words';
    like words($first), qr/Sessions for Kite Club .* Kite Hall: 9 seats/, 'with its own program and place';
    unlike $first->tx->res->body, qr/Robot/, 'and nothing of the other';
};

subtest 'the page offers whom the step accepts' => sub {
    my $first = browser_of('first');
    go_to( $first, Robot => 'generate-events' );
    my $field   = 'teacher_assignments[' . $place{Robot}->id . ']';
    my %offered = map { $_->text => $_->attr('value') } $first->tx->res->dom->find(qq{select[name="$field"] option})->each;
    is delete $offered{Me}, '', 'nobody need be chosen';
    is $offered{ $person{$_}->name }, $person{$_}->id, "$_ is offered by name" for qw( first second helper );
    ok !exists $offered{ $person{mother}->name }, 'a parent is not';

    my $before = $db->query('SELECT count(*) FROM events')->array->[0];
    send_form( $first, answers( Robot => 'generate-events' ), $field => $person{mother}->id );
    like words($first), qr/Choose a teacher from your staff and administrators/, 'and is refused when posted anyway';
    is $db->query('SELECT count(*) FROM events')->array->[0], $before, 'with nothing made';

    send_form( $first, answers( Robot => 'generate-events' ), $field => $person{helper}->id );
    like words($first), qr/Robot Club: 1 session/, 'one who is offered is accepted';
};

done_testing;
