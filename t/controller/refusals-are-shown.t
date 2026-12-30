#!/usr/bin/env perl
# ABOUTME: Every page of a step that can refuse says why: each shipped one is written with an error, and program-creation over HTTP.
# ABOUTME: A step is found by its class, or by a later one that refuses its answers. What is passed over is in %NOBODY_ANSWERS.
use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use Test::More;
use Mojo::File qw( path );
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows );
use Test::Registry::Mojo;
use Registry;
use Registry::DAO::ProgramType;
use Registry::DAO::Tenant;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::WorkflowScreen;

local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);
my $owner = Registry::DAO::Tenant->platform($db)->primary_user($db);    # admin and operator, whom every page admits

# Whether $step of $workflow can refuse. One of the plain class keeps what it is sent, unless it has answers defined or a later
# step looks at them (refuse_answers).
sub can_refuse ( $workflow, $step ) {
    my $plain = 'Registry::DAO::WorkflowStep';
    return path( 'lib', split /::/, $step->class . '.pm' )->slurp =~ /\berrors\s*=>|_validation_errors/ if $step->class ne $plain;
    return true if $step->outcome_definition_id;
    while ( $step = $step->next_step($db) ) { return true if $step->can('refuse_answers') != $plain->can('refuse_answers') }
    return false;
}

# Steps that can refuse, whose page nobody answers or that have none.
my %NOBODY_ANSWERS = (
    'entitlement-stripe-move/apply-refund'  => 'a job runs it',
    'entitlement-stripe-move/apply-dispute' => 'a job runs it',
    'in-studio-booking/done'                => 'the last page, which only tells',
    'session-checkout/done'                 => 'the last page, which only tells',
    'page-editor/pages'                     => 'it has screens of its own, which show what is wrong (t/controller/page-editor*.t)',
);

subtest 'every page of a step that can refuse shows why' => sub {
    my $app = Test::Registry::Mojo->new('Registry')->app;
    $app->controller_class('Registry::Controller');
    my %looked_at;
    for my $workflow ( sort { $a->slug cmp $b->slug } Registry::DAO::Workflow->find( $db, {} ) ) {
        for my $slug ( map { $_->{slug} } $workflow->get_ordered_steps($db)->@* ) {
            my $step = $workflow->get_step( $db, { slug => $slug } );
            my $name = $workflow->slug . "/$slug";
            next if $NOBODY_ANSWERS{$name} || !can_refuse( $workflow, $step );
            $looked_at{$name} = true;

            my $c = $app->build_controller;
            $c->req->url->parse("/$name");
            $c->stash( current_user => { ( map { $_ => $owner->$_ } qw( id username name email user_type ) ), role => 'admin' }, 'mojo.session' => {} );
            my $run  = Registry::DAO::WorkflowRun->unsaved( $workflow, {} );
            my $html = eval {
                my $page = Registry::WorkflowScreen::of_step( $c, $c->runner, $run, $step,
                    errors => [ 'The kiln is <full>', { field => 'kiln', message => 'The clay is dry' } ] );
                $c->render_to_string( %$page, format => 'html' );
            };
            ok defined $html, "$name is written" or diag $@;

            # This one works out itself why the booking cannot move, and says that in place of what it is given.
            my @says = $name eq 'entitlement-change/decide' ? 'Choose a booking to change' : ( 'The kiln is &lt;full&gt;', 'The clay is dry' );
            like $html // '', qr/\Q$_\E/, "and says: $_" for @says;
            unlike $html // '', qr/HASH\(0x/, 'in words';
        }
    }
    cmp_ok scalar( keys %looked_at ), '>', 60, 'they are all looked at';
    ok $looked_at{"tenant-signup/$_"}, "and $_ of the signup, which a later step refuses" for qw( profile users );
};

my $t = Test::Registry::Mojo->new('Registry');
$t->ua->max_redirects(1);
authenticate_as( $t, $owner );

# A run of $slug in the browser at the first step after these answers, and its address.
sub at_step ( $slug, @answers ) {
    $t->reset_session;
    authenticate_as( $t, $owner );
    $t->post_ok("/$slug")->status_is(200);
    for my $answers (@answers) { $t->post_ok( $t->tx->req->url->path->to_string => form => {%$answers} )->status_is(200) }
    return $t->tx->req->url->path->to_string;
}

# Sends $form, and what the page says then: at the top, and beside the fields, by name.
sub refused ( $address, $form ) {
    $t->post_ok( $address => form => {%$form} )->status_is(200);
    is $t->tx->req->url->path->to_string, $address, 'the same page comes back';
    my $dom = $t->tx->res->dom;
    my %by;
    for my $field ( $dom->find('[aria-invalid="true"]')->each ) {
        my $id = $field->attr('aria-describedby') // '';
        $by{ $field->attr('name') } = $dom->at(qq{[id="$id"]})->text;
    }
    return ( $dom->find('[role="alert"] li')->map('text')->to_array, \%by );
}

subtest 'program-creation says what is wrong, at the top and by the field' => sub {
    my %type       = ( program_type_slug => 'summer-camp' );
    my %curriculum = ( name => 'Clay', description => 'We build.' );
    my ( $top, $by ) = refused( at_step('program-creation'), { program_type_slug => 'nowhere' } );
    is_deeply [ $top, $by ], [ ['Invalid program type selected'], {} ], 'a type that is none';

    ( $top, $by ) = refused( at_step( 'program-creation', \%type ), { name => '', description => '' } );
    is_deeply $top, [ 'Program name is required', 'Program description is required' ], 'a program without a name';
    is_deeply $by, { name => $top->[0], description => $top->[1] }, 'each beside its field';

    my $requirements = at_step( 'program-creation', \%type, \%curriculum );
    ( $top, $by ) = refused( $requirements, { min_age => 'five', max_age => '', default_start_time => 'noon' } );
    is_deeply $top, [ 'Minimum age must be a whole number from 0 to 99', 'Default start time must be a time like 15:30' ], 'what is no number and no time';
    is_deeply $by, { min_age => $top->[0], default_start_time => $top->[1] }, 'each beside its field';
    ( $top, $by ) = refused( $requirements, { min_age => 15, max_age => 5 } );
    is_deeply [ $top, $by ], [ ['Minimum age cannot be greater than maximum age'], { min_age => 'Minimum age cannot be greater than maximum age' } ], 'ages the wrong way round';
    $t->get_ok($requirements)->status_is(200);
    ok !$t->tx->res->dom->at('[role="alert"], [aria-invalid]'), 'opened again it says nothing';

    my $review = at_step( 'program-creation', \%type, \%curriculum, { min_age => 5 } );
    $db->query(q{ALTER TABLE projects ADD CONSTRAINT no_clay CHECK (name <> 'Clay')});
    ($top) = refused( $review, { confirm => 1 } );
    $db->query('ALTER TABLE projects DROP CONSTRAINT no_clay');
    is_deeply $top, ['Failed to create program. Please try again.'], 'a program that cannot be made';
};

subtest 'the lists say that a record is gone or was never there' => sub {
    Test::Registry::Fixtures::create_location( $db, { name => 'Hall', slug => 'hall' } );
    my $gone = '00000000-0000-4000-8000-000000000000';
    my ($top) = refused( at_step('location-management'), { action => 'edit', id => $gone } );
    is_deeply $top, ["Unknown location: $gone"], 'a location';
    ($top) = refused( at_step('location-management'), { action => 'edit', id => 'x' } );
    is_deeply $top, ['Unknown location: x'], 'one whose id is none';
    ($top) = refused( at_step('entitlement-refund'), { entitlement_id => 'x' } );
    is_deeply $top, ['Choose a booking to refund'], 'a booking to refund';
    ($top) = refused( at_step('entitlement-change'), { entitlement_id => 'x' } );
    is_deeply $top, ['Choose a booking to change'], 'or to change';
    ($top) = refused( at_step('program-type-management'), { action => 'edit', slug => 'nowhere' } );
    is_deeply $top, ['Unknown program type: nowhere'], 'a program type';
};

done_testing;
