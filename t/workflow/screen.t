#!/usr/bin/env perl
# ABOUTME: Registry::WorkflowScreen gives a caller that is no browser the page that the browser would get.
# ABOUTME: What the browser gets is read off the real application as it renders, for every shipped workflow.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use utf8;
use warnings;
use lib qw(lib t/lib);

use Mojo::DOM;
use Mojo::Transaction::HTTP;
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows join_tenant tenant_authored_row );
use Test::Registry::Mojo;
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::Controller;
use Registry::DAO::Tenant;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowStep;
use Registry::WorkflowRunner;
use Registry::WorkflowScreen;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $admin = Test::Registry::Fixtures::create_user( $dao, { username => 'screen_ada', name => 'Screen Ada', email => 'ada@screen.test', user_type => 'admin' } );
join_tenant( $dao, $admin, 'admin' );
my %ADMIN = ( ( map { $_ => $admin->$_ } qw( id username name email user_type ) ), role => 'admin' );

# What the application was asked to render first for the last request, which is the page: its layout and parts come later.
my $rendered;
my $t = Test::Registry::Mojo->new('Registry');
$t->ua->max_redirects(0);
my $app = $t->app;
$app->hook( before_dispatch => sub ($c) { $rendered = undef } );
$app->hook( before_render   => sub ( $c, $args ) { $rendered //= {%$args} } );
authenticate_as( $t, $admin );

# What the browser gets at $path: the arguments of render, without the handler that Registry::Controller->render chose.
my sub shown ( $path, %headers ) {
    $t->get_ok( $path => \%headers )->status_is(200);
    delete $rendered->{handler};
    return $rendered;
}

# A controller that no route led to, for whoever $user is, at $host.
my @txs;    # a controller holds its transaction weakly
my sub elsewhere ( $user = undef, $host = undef ) {
    push @txs, Mojo::Transaction::HTTP->new;
    $txs[-1]->req->headers->host($host) if $host;
    my $c = Registry::Controller->new( app => $app, tx => $txs[-1] );
    $c->stash( current_user => {%$user} ) if $user;
    return $c;
}
my $runner = Registry::WorkflowRunner->new( app => $app, dao => $dao, tenant => 'registry', user => {%ADMIN}, started_by => 'staff' );

my sub workflow_named ($slug) { return Registry::DAO::Workflow->find( $db, { slug => $slug } ) // die "no workflow $slug" }
my sub step_of        ( $run, $slug ) { return Registry::DAO::WorkflowStep->find( $db, { workflow_id => $run->workflow_id, slug => $slug } ) }
my sub has_landing    ($slug) { return -e "templates/$slug/index.html.ep" }
my sub of_step ( $run, $step, %opt ) { return Registry::WorkflowScreen::of_step( elsewhere( \%ADMIN ), $runner, $run, $step, %opt ) }

my @SHIPPED = sort map { $_->{slug} } Registry::DAO::Workflow->rows_in_schema( $db, 'registry' );
cmp_ok scalar @SHIPPED, '>', 30, 'the shipped workflows are there';

# $ours is what WorkflowScreen gave: the same keys as the browser's page, and the same in each.
my sub same_page ( $ours, $browsers, $what ) {
    is_deeply [ sort keys %$ours ], [ sort keys %$browsers ], "$what: the same keys";
    is_deeply $ours, $browsers, "$what: and the same in them";
    return;
}

subtest 'each first step gets what the browser gives it' => sub {
    my $compared = 0;
    for my $slug (@SHIPPED) {
        my $workflow = workflow_named($slug);
        my $first    = $workflow->first_step($db);

        # A page and nothing more has no address of a step, and a workflow that a job starts has no page.
        next if $first->can('page_only') && $first->page_only;
        if ( $workflow->background($db) ) {
            $t->get_ok("/$slug")->status_is( 404, "$slug: no page" );
            next;
        }

        # Behind a landing page, a step has a page only once a run has begun.
        my $path = "/$slug";
        if ( has_landing($slug) ) {
            my $run = $runner->create_run($workflow);
            $runner->begin( $run, { sent => {}, is_form => 1 } );
            $run->update_data( $db, { user_id => $admin->id } );
            $path = "/$slug/@{[ $run->id ]}/@{[ $run->next_step($db)->slug ]}";
        }

        # The first step that is shown: some have nothing to ask, and are passed when the run begins.
        my $browsers = shown($path);
        my $step     = step_of( $browsers->{run}, $browsers->{step} );
        same_page( of_step( $browsers->{run}, $step ), $browsers, $slug );
        $compared++;
    }
    cmp_ok $compared, '>', 20, 'most workflows have such a page';

    my $run = $runner->create_run( workflow_named('location-management') );
    ok !eval { of_step( $run, $run->next_step($db), error => ['x'] ); 1 }, 'an option that is not known dies';
    like $@, qr/of_step has no option error /, 'and is named';
};

subtest 'a step that has several pages, or none for what is asked' => sub {
    my $whole = shown('/admin-dashboard');
    my ( $run, $step ) = ( $whole->{run}, workflow_named('admin-dashboard')->first_step($db) );
    my $address = "/admin-dashboard/@{[ $run->id ]}/@{[ $step->slug ]}";
    my %asked   = ( section => 'program_overview', range => 'all' );

    my $part = of_step( $run, $step, params => \%asked );
    is $part->{template}, 'admin-dashboard/program_overview', 'the part that was asked for';
    same_page( $part, shown("$address?section=program_overview&range=all"), 'a part' );

    is shown('/admin-dashboard?section=program_overview')->{template}, $part->{template}, 'also at the address of the workflow';

    is of_step( $run, $step, params => { section => 'nope' } ), undef, 'nothing for a part that is not there';
    $t->get_ok("$address?section=nope")->status_is( 404, 'as in the browser' );
};

subtest 'a refusal over HTMX is shown' => sub {
    $t->post_ok('/session-setup')->status_is(302);
    my $address = $t->tx->res->headers->location;

    # With HTMX a refusal is not kept for the next request, so this page has to show it.
    $t->post_ok( $address => { 'HX-Request' => 'true' } => form => {} )->status_is(200)->text_like( '.alert-error li', qr/Choose one of your programs/, 'the refusal' );
};

subtest 'an address that names no step is not found' => sub {
    $t->post_ok('/session-setup')->status_is(302);
    my $address = $t->tx->res->headers->location =~ s{[^/]+\z}{no-such-step}r;
    for my $asked ( $address, "$address?payment_intent=pi_none" ) {
        $t->get_ok($asked)->status_is( 404, $asked );
        $t->text_is( '.error-page h1' => 'Not found', 'with the page of the site that says so' );
    }
};

subtest 'a landing page gets what the browser gives it' => sub {
    my @landing = grep { has_landing($_) } @SHIPPED;
    cmp_ok scalar @landing, '>', 5, 'there are landing pages';
    for my $slug (@landing) {
        my $workflow = workflow_named($slug);
        my $ours = Registry::WorkflowScreen::of_landing( elsewhere( \%ADMIN ), $workflow, $workflow->first_step($db) );
        same_page( $ours, shown("/$slug"), $slug );
        is $ours->{action}, "/$slug", "$slug: its form starts it";
    }

    # Nobody signed in, at a page that only the platform's admins may see.
    my $visitor = Test::Registry::Mojo->new('Registry');
    $visitor->ua->max_redirects(0);
    my $refused = 0;
    for my $slug (@landing) {
        my $workflow = workflow_named($slug);
        my $first    = $workflow->first_step($db);
        next if !$first->isa('Registry::DAO::WorkflowSteps::PlatformPage');
        isa_ok Registry::WorkflowScreen::of_landing( elsewhere(), $workflow, $first ), 'Registry::Refusal', "$slug for a visitor";
        $visitor->get_ok("/$slug")->status_isnt( 200, "$slug: nor does the browser get it" );
        $refused++;
    }
    cmp_ok $refused, '>', 3, 'the pages of the platform refuse';

    # A tenant that wrote a signup of its own passes the gate of roles, and is refused by the page.
    my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'Screen Tenant', slug => 'screentenant', users => [] } );
    accept_solo( $db, $tenant );
    $tenant->add_user( $db, $admin, 0, 'admin' );
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', 'screentenant', $admin->id );
    my $tdb    = $dao->connect_schema('screentenant')->db;
    my $signup = tenant_authored_row( $tdb, 'tenant-signup',
        { slug => 'landing', class => 'Registry::DAO::WorkflowSteps::SignupPlace' }, { slug => 'profile', class => 'Registry::DAO::WorkflowStep' } );
    my $host = 'screentenant.localhost';
    $t->get_ok( '/tenant-signup' => { Host => $host } )->status_is( 403, 'the browser is refused' );
    isa_ok Registry::WorkflowScreen::of_landing( elsewhere( \%ADMIN, $host ), $signup, $signup->first_step($tdb) ), 'Registry::Refusal', 'and so is everyone else';
};

subtest 'a value that cannot be a variable is left out' => sub {
    my $run   = $runner->create_run( workflow_named('tenant-signup') );
    my $step  = step_of( $run, 'profile' );    # it gives its page all that the run has
    my $plain = of_step( $run, $step );

    # Each names something that render, the screen or the application sets, or cannot be the name of a variable.
    my @kept_out = ( qw( template layout extends inline text json handler format action run step workflow workflow_progress
        errors_json data_json self c current_user tenant refused title_html _section _not_found ), 'two words', 'a.dot', '9lives', "line\n", "gr\N{U+F6}\N{U+DF}e" );
    $run->update_data( $db, { ( map { $_ => 'PLANTED' } @kept_out ), an_answer => 'shown' } );

    my $page = of_step( $run, $step );
    is $page->{an_answer}, 'shown', 'an answer is a variable';
    is_deeply [ grep { !exists $plain->{$_} } sort keys %$page ], ['an_answer'], 'and the only new one';
    is_deeply [ grep { ( $page->{$_} // '' ) eq 'PLANTED' } sort keys %$page ], [], 'nothing takes the place of what is given';
    is $page->{template}, $plain->{template}, 'the template is still that of the step';

    my $c = elsewhere( \%ADMIN );
    $c->stash( an_answer => 'from the application' );
    ok !exists Registry::WorkflowScreen::of_step( $c, $runner, $run, $step )->{an_answer}, 'nor does it hide what is in the stash';

    # A page of the theme gets what its step prepared whole, under one key.
    my $on_theme = $runner->create_run( workflow_named('location-management') );
    $on_theme->update_data( $db, { template => 'PLANTED', layout => 'PLANTED', an_answer => 'shown' } );
    my $details = step_of( $on_theme, 'location-details' );
    my $of_theme = of_step( $on_theme, $details );
    is $of_theme->{template}, 'location-management/location-details', 'a page of the theme has its own name';
    ok exists $of_theme->{step_data} && !exists $of_theme->{layout} && !exists $of_theme->{an_answer}, 'and its data apart';
};

subtest 'the review page posts to its step from anywhere' => sub {
    my $run  = $runner->create_run( workflow_named('tenant-signup') );
    my $c    = elsewhere( \%ADMIN );
    my $page = Registry::WorkflowScreen::of_step( $c, $runner, $run, step_of( $run, 'review' ) );
    my $dom  = Mojo::DOM->new( $c->render_to_string(%$page) );

    my $of_run = "/tenant-signup/@{[ $run->id ]}";
    is $page->{action}, "$of_run/review", 'the address of its step';
    is $dom->at('#review-form')->attr('action'), $page->{action}, 'its form posts there';
    is_deeply $dom->find('a.edit-btn')->map( attr => 'href' )->to_array, [ "$of_run/profile", "$of_run/users" ], 'and it leads to the steps it is about';
};

done_testing;
