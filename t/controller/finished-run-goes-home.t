#!/usr/bin/env perl
# ABOUTME: A run that finishes with no continuation sends its person to their home (/ with none or nobody signed in).
# ABOUTME: Plain posts get a 302, HTMX posts an HX-Redirect; a continuation still returns to its parent, and nothing in the request moves the target.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use experimental qw(signatures);
use lib qw(lib t/lib);

use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows join_tenant );
use Registry::DAO qw(User WorkflowRun);
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowStep;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

# Public throwaway workflows anyone may run on the platform host: one of two passthrough
# steps, one of a single step, and a parent whose child is a continuation.
my sub passthrough_workflow ( $slug, @steps ) {
    my $workflow = Registry::DAO::Workflow->create( $db,
        { name => $slug, slug => $slug, description => $slug, first_step => $steps[0], public => 1 } );
    my $previous;
    for my $step (@steps) {
        $previous = Registry::DAO::WorkflowStep->create( $db, {
            workflow_id => $workflow->id,
            slug        => $step,
            description => $step,
            class       => 'Registry::DAO::WorkflowStep',
            $previous ? ( depends_on => $previous->id ) : (),
        } );
    }
    return $workflow;
}
my $two    = passthrough_workflow( 'fgh-two', qw( landing complete ) );
my $one    = passthrough_workflow( 'fgh-one', qw( only ) );
my $parent = passthrough_workflow( 'fgh-parent', qw( listing chosen ) );
my $child  = passthrough_workflow( 'fgh-child', qw( info done ) );

my $HTMX = { 'HX-Request' => 'true' };

# The admin and their home: user-creation finishes with no continuation.
my $admin = $dao->create( User => {
    username => 'fgh_admin', user_type => 'admin', name => 'Finished Admin', email => 'fgh-admin@test.com' } );
join_tenant( $dao, $admin, 'admin' );

my $at = Test::Registry::Mojo->new('Registry');
$at->app->helper( dao => sub { $dao } );
authenticate_as( $at, $admin );
my $ADMIN_HOME = do {
    my $c = $at->app->build_controller;
    $c->stash( current_user => { id => $admin->id } );
    $c->home_url( { user => { id => $admin->id }, role => 'admin', tenant => 'registry' } );
};
like $ADMIN_HOME, qr{\A/[a-z-]+\z}, "the admin has a home of their own ($ADMIN_HOME)";

# Walk user-creation to its last step and post it with $headers. Returns the last step's URL.
my sub create_user ( $username, $headers = {}, $form = {} ) {
    my $url = $at->get_ok('/user-creation')->status_is(200)->tx->res->dom->at('form[action]')->{action};
    $url = $at->post_ok( $url => form => {} )->status_is(302)->tx->res->headers->location;
    $url = $at->get_ok($url)->status_is(200)->tx->res->dom->at('form[action]')->{action};
    $url = $at->post_ok( $url => form => { username => $username, password => 'correct-horse-battery', user_type => 'staff' } )
      ->status_is(302)->tx->res->headers->location;
    $url = $at->get_ok($url)->status_is(200)->tx->res->dom->at('form[action]')->{action};
    $at->post_ok( $url => $headers => form => $form );
    return $url;
}

my sub users_named ($username) { $db->select( 'users', 'count(*)', { username => $username } )->array->[0] }

subtest 'a finished run redirects its person home' => sub {
    create_user('fgh.plain');
    $at->status_is(302)->header_is( Location => $ADMIN_HOME, 'the last post lands on the home' )
      ->header_is( 'HX-Redirect' => undef );
    is users_named('fgh.plain'), 1, 'and the run did its work';
    $at->content_unlike(qr/\ADONE\z/, 'no DONE body');
};

subtest 'an HTMX final post is told where home is' => sub {
    create_user( 'fgh.htmx', $HTMX );
    ok $at->tx->res->code == 200 || $at->tx->res->code == 204, 'answers 200 or 204, not a redirect HTMX would follow';
    $at->header_is( 'HX-Redirect' => $ADMIN_HOME, 'HX-Redirect names the home' )->header_is( Location => undef );
    is users_named('fgh.htmx'), 1, 'and the run did its work';
};

subtest 'home redirect is not open' => sub {
    my %elsewhere = (
        Referer         => 'https://evil.example/phish',
        'HX-Current-URL' => 'https://evil.example/phish',
        Origin          => 'https://evil.example',
    );
    my %fields = map { $_ => 'https://evil.example/phish' } qw( return_to redirect redirect_to next home url );

    create_user( 'fgh.open', \%elsewhere, \%fields );
    $at->status_is(302)->header_is( Location => $ADMIN_HOME, 'Location ignores the Referer and the form' );

    create_user( 'fgh.open.htmx', { %elsewhere, %$HTMX }, \%fields );
    $at->header_is( 'HX-Redirect' => $ADMIN_HOME, 'HX-Redirect ignores HX-Current-URL and the form' );

    my $replay = $at->tx->req->url->path->to_string;
    $at->post_ok( $replay => { %elsewhere, %$HTMX } => form => \%fields )
      ->header_is( 'HX-Redirect' => $ADMIN_HOME, 'and so does a replay of it' );
};

subtest 'replayed final post creates nothing' => sub {
    my $last = create_user('fgh.replay');
    $at->status_is(302);
    is users_named('fgh.replay'), 1, 'one account';

    $at->post_ok( $last => form => {} );
    cmp_ok $at->tx->res->code, '<', 500, 'a replay is not a server error';
    $at->status_is(302)->header_is( Location => $ADMIN_HOME, 'it is sent home' );
    $at->post_ok( $last => $HTMX => form => {} )->header_is( 'HX-Redirect' => $ADMIN_HOME, 'under HTMX too' );
    is users_named('fgh.replay'), 1, 'still one account';
};

subtest 'no home goes to slash' => sub {
    # Anonymous: every finishing path (a single-step start, a last step, a replay) answers /.
    my $t = Test::Registry::Mojo->new('Registry');
    $t->app->helper( dao => sub { $dao } );

    $t->post_ok('/fgh-one')->status_is(302)->header_is( Location => '/', 'a one-step run started and finished goes to /' );

    $t->post_ok('/fgh-two')->status_is(302);
    my ($run_id) = $t->tx->res->headers->location =~ m{/fgh-two/([^/]+)/};
    $t->post_ok("/fgh-two/$run_id/complete")->status_is(302)->header_is( Location => '/', 'a last step goes to /' );
    $t->post_ok("/fgh-two/$run_id/complete" => $HTMX)->header_is( 'HX-Redirect' => '/', 'a replay under HTMX goes to /' );

    $t->post_ok('/fgh-two')->status_is(302);
    ($run_id) = $t->tx->res->headers->location =~ m{/fgh-two/([^/]+)/};
    $t->post_ok( "/fgh-two/$run_id/complete" => $HTMX );
    ok $t->tx->res->code == 200 || $t->tx->res->code == 204, 'an anonymous HTMX final post is not redirected';
    $t->header_is( 'HX-Redirect' => '/', 'it is told /' )->header_is( Location => undef );

    # A person whose homes the gate all refuses (each disabled) goes to / too.
    my @homes = map { $_->slug } Registry::DAO::Workflow->homes_for_role( $db, 'admin' );
    ok @homes, 'the admin role has homes to refuse';
    $db->update( 'workflows', { disabled_at => \'now()' }, { slug => { -in => \@homes } } );
    create_user('fgh.homeless');
    $at->status_is(302)->header_is( Location => '/', 'with every home refused, the admin goes to /' );
    create_user( 'fgh.homeless.htmx', $HTMX );
    $at->header_is( 'HX-Redirect' => '/', 'and under HTMX is told /' );
    $db->update( 'workflows', { disabled_at => undef }, { slug => { -in => \@homes } } );
};

subtest 'a continuation still returns to its parent' => sub {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->app->helper( dao => sub { $dao } );

    $t->post_ok('/fgh-parent')->status_is(302);
    my $parent_run = $parent->latest_run($db);
    $t->post_ok( "/fgh-parent/${\ $parent_run->id}/callcc/fgh-child" )->status_is(302);
    my ($child_run) = $dao->find( WorkflowRun => { id => $child->latest_run($db)->id } );
    is $child_run->continuation_id, $parent_run->id, 'the child continues the parent';

    $t->post_ok("/fgh-child/${\ $child_run->id}/done")->status_is(302)
      ->header_like( Location => qr{/fgh-parent/${\ $parent_run->id}/chosen\z}, 'back to the parent, not home' );
};

done_testing;
