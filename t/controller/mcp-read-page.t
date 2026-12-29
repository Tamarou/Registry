#!/usr/bin/env perl
# ABOUTME: A page is written for the Claude connector without a run: nothing changes, no session begins, and nobody is named.
# ABOUTME: Each page is asked for inside a real call to /mcp, by a tool that only this test has, as each person who may see it.
use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use Object::Pad;
use Test::Mojo;
use Test::More;
use DateTime;
use Mojo::DOM;
use Mojo::File qw( path tempdir );
use Mojo::JSON qw(encode_json);
use Mojo::Util qw( html_unescape trim url_unescape );
use Test::Registry::AdminData qw( family_with_child paid_booking );
use Test::Registry::Connector qw( connector_tenant connected_client mcp );
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows own_run_right );
use Test::Registry::MadeTheme qw( component_class make_theme );
use Test::Registry::Mojo;
use Test::Registry::RefundDebt qw( owe_increment );
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::SoloVersion qw( accept_solo );
use Test::Registry::WritingStep;
use Registry;
use Registry::DAO::EntitlementRequest;
use Registry::DAO::Family;
use Registry::DAO::Notification;
use Registry::DAO::Tenant;
use Registry::DAO::WaitlistEntry;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::MCP;
use Registry::MCP::PageText;
use Registry::MCP::Stops;
use Registry::PriceOps::PlatformTerms ();
use Registry::Theme;
use Registry::WorkflowScreen;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw( output failure_output todo_output );

local $ENV{REGISTRY_BASE_DOMAINS}        = 'localhost';
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;
my $STOPS = 'Registry::MCP::Stops';

# The platform, and a tenant that has every workflow.
import_all_workflows($dao);
my $members = connector_tenant( $dao, 'sacp' );
import_all_workflows( $dao->connect_schema('sacp'), rights => 0 );
accept_solo( $dao, $members->{tenant} );
my $alex = Registry::DAO::Tenant->platform( $dao->db )->primary_user( $dao->db );

# Who must never be named: no other word in Registry is like these.
my %NAMED = (
    child       => 'Zephyrine Quillfeather',
    parent      => 'Ottoline Brackenbury',
    parent_mail => 'ottoline.brackenbury@family.test',
    payer       => 'Peregrine Thistlewood',
    payer_mail  => 'peregrine.thistlewood@payer.test',
);
my $NAMES = join '|', qw( zephyrine quillfeather ottoline brackenbury family\.test peregrine thistlewood payer\.test );

# Puts the family wherever a page can show one, in the schema of $db: a booking, a request, a place in line, one that is
# offered, a refund that is owed, and notifications.
sub seed_family ( $db ) {
    my $day = sub ($n) { DateTime->now( time_zone => 'America/New_York' )->add( days => $n )->ymd };
    my ( $payer, $sibling ) = family_with_child( $db, parent_name => $NAMED{payer}, parent_email => $NAMED{payer_mail}, child_name => 'Quillfeather Minor' );
    my ( $parent, $child ) = family_with_child( $db, parent_name => $NAMED{parent}, parent_email => $NAMED{parent_mail}, child_name => $NAMED{child} );
    my $session = make_session( $db, time_zone => 'America/New_York', days => [ $day->(2), $day->(3) ], capacity => 1,
        waitlist => { kind => 'queue', offer_hold_hours => 24 } );
    my ( $booking, $payment ) = paid_booking( $db, $session, session_offer( $db, $session ), $payer, $sibling, 25000, ends_at => '2099-01-01T00:00:00Z' );
    my $flow = Registry::DAO::Workflow->create( $db, { slug => 'read-page-flow', name => 'A run that waits' } );
    own_run_right( $db, $flow );
    Registry::DAO::EntitlementRequest->open( $db, { entitlement_id => $booking->id, kind => 'refund',
        workflow_run_id => $flow->new_run( $db, {} )->id, outcome => { amount_cents => 1000 }, requested_by => $payer->id } );
    owe_increment( $db, $payment, 1500 ) or die 'the refund is owed';
    Registry::DAO::WaitlistEntry->join( $db, { resource_id => $session->id, family_member_id => $child->id, payer_user_id => $parent->id } );
    Registry::DAO::Notification->create( $db, { user_id => $parent->id, type => $_, channel => 'in_app',
        subject => "A place for $NAMED{child}", message => "$NAMED{parent}, there is news of $NAMED{child}." } ) for qw( waitlist_offer attendance_missing );
    return { session => $session, parent => $parent };
}
my %family;

# Puts another child of the tenant's family in line, whose name ends with these words.
sub one_more_in_line ( $db, $words ) {
    my ( $session, $parent ) = $family{sacp}->@{qw( session parent )};
    my $child = Registry::DAO::Family->add_child( $db, $parent->id, { child_name => "$NAMED{child} $words", birth_date => '2019-01-01', grade => '1' } );
    Registry::DAO::WaitlistEntry->join( $db, { resource_id => $session->id, family_member_id => $child->id, payer_user_id => $parent->id } );
    return;
}

%family = map { $_ => seed_family( $dao->connect_schema($_)->db ) } qw( registry sacp );

# What runs inside the call of the tool "probe", with the controller of the request.
my $does;
Registry::MCP->server->tool( name => 'probe', description => 'for this test', scopes => ['registry:read'],
    code => sub ( $tool, $args ) { $does->( $tool->context->controller ); return $tool->text_result('done') } );

# As claude.ai asks: without a cookie or a token of a form, which Test::Registry::Mojo would open the front page for.
my $m = Test::Mojo->new( Test::Registry::Mojo->new('Registry')->app );
$m->ua->max_redirects(0);
my @logged;
$m->app->log->unsubscribe('message');
$m->app->log->level('info');
$m->app->log->on( message => sub ( $log, $level, @lines ) { push @logged, "$level: @lines" } );

my %WHO = (
    ( map { $_ => { user => $members->{$_}, host => 'sacp.localhost' } } qw( admin staff finance_staff ) ),
    platform => { user => $alex, host => 'localhost' },
);
$_->{token} = connected_client( Test::Registry::Mojo->new('Registry'), $_->@{qw( host user )} )->{access_token} for values %WHO;

# What $code gives, run in the controller of a call to /mcp by $who. It dies of what $code died of.
sub in_call ( $who, $code, $headers = {} ) {
    my ( $given, $death );
    $does = sub ($c) {
        $given = eval { $code->($c) };
        $death = $@;
        return;
    };
    my $person = $WHO{$who};
    my $answer = mcp( $m, $person->{host}, $person->{token}, 'tools/call', { name => 'probe', arguments => {} }, $headers );
    is $answer->{result}{content}[0]{text}, 'done', "$who: the call is answered" or diag explain $answer;
    die $death if $death;
    return $given;
}

# The first page of $slug, written for $who, or undef when they are refused.
sub read_page ( $who, $slug, $filters = {}, $headers = {} ) {
    return in_call( $who, sub ($c) { $c->page_html( $c->workflow($slug), $filters ) }, $headers );
}

# Whether the gate admits $who to $slug.
sub is_admitted ( $who, $slug ) { return in_call( $who, sub ($c) { scalar $c->may_start_workflow($slug) } ) }

# A browser of $who, who is signed in there.
my %browser;
sub browser_get ( $who, $path, %headers ) {
    my $t = $browser{$who} //= do {
        my $new = Test::Registry::Mojo->new('Registry');
        $new->ua->max_redirects(3);
        authenticate_as( $new, $WHO{$who}{user} );
        $new;
    };
    $t->get_ok( $path => { Host => $WHO{$who}{host}, %headers } )->status_is(200);
    return $t->tx->res;
}

sub words ($html) { return trim( Mojo::DOM->new($html)->all_text =~ s/\s+/ /gr ) }

my @PAGES = sort keys %Registry::MCP::Stops::PAGE;

# What each table of the platform and of the tenant holds, and the queue of jobs: how many rows, and a hash of them all. Two
# are left out, because any call of a tool changes them: its use is metered, and its token notes when it was used.
sub table_contents ( $db = $dao->db ) {
    my $tables = $db->query( q{SELECT format('%I.%I', schemaname, tablename) FROM pg_tables
        WHERE schemaname IN ('registry', 'sacp', 'public') AND tablename NOT IN ('metering_events', 'oauth_tokens')} )->arrays;
    return { map { $_->[0] => $db->query("SELECT count(*) || ' ' || coalesce(md5(string_agg(md5(t::text), '' ORDER BY md5(t::text))), '') FROM $_->[0] t")->array->[0] } @$tables };
}

# Every open page as each person, read once: its HTML, or undef, and what cookie its answer sets.
# The server starts with the first call, and imports the outcome definitions then, so one that does nothing goes before.
in_call( admin => sub ($c) { return } );
my $before_reading = table_contents();
my %read;
for my $slug (@PAGES) {
    $read{$slug}{$_} = { html => read_page( $_, $slug ), cookie => $m->tx->res->headers->set_cookie } for sort keys %WHO;
}
my $after_reading = table_contents();

subtest 'each open page is rendered' => sub {
    is scalar @PAGES, 12, 'there are twelve';
    my %seen_by;
    for my $slug (@PAGES) {
        for my $who ( sort keys %WHO ) {
            my $html = $read{$slug}{$who}{html};
            is defined $html ? 1 : 0, is_admitted( $who, $slug ) ? 1 : 0, "$slug is written for $who if the gate admits them" or next;
            next if !defined $html;
            $seen_by{$slug}{$who} = 1;
            my $page = Mojo::DOM->new($html);
            ok $page->at('html > body main'), "$slug, $who: it is whole";
            ok length $page->at('title')->text, "$slug, $who: with its title";
        }
        ok $seen_by{$slug}, "$slug is for somebody";
    }
    is_deeply [ sort keys $seen_by{'admin-dashboard'}->%* ], [qw( admin finance_staff platform staff )], 'the dashboard is for admins and staff';
    is_deeply [ sort keys $seen_by{'platform-runbook'}->%* ], ['platform'], 'and the runbook for the platform';
};


subtest 'reading adds no row' => sub {
    cmp_ok scalar( keys %$before_reading ), '>', 50, 'there are tables to look at';
    ok $before_reading->{'sacp.workflow_runs'}, 'one of them has the runs';
    is_deeply $after_reading, $before_reading, 'each holds after the pages were read what it held before';

    my $db = $dao->connect_schema('sacp')->db;
    my $tx = $db->begin;
    $db->query(q{UPDATE locations SET name = name || ' changed'});
    my $changed = table_contents($db);
    is_deeply [ grep { $changed->{$_} ne $before_reading->{$_} } sort keys %$changed ], ['sacp.locations'], 'a row that is only changed would be seen';
};

subtest 'no answer sets a cookie' => sub {
    for my $slug (@PAGES) {
        for my $who ( sort keys %WHO ) {
            my $html = $read{$slug}{$who}{html} // next;
            ok length( Mojo::DOM->new($html)->at('meta[name=csrf-token]')->attr('content') ), "$slug, $who: its layout made a token";
            is $read{$slug}{$who}{cookie}, undef, "$slug, $who: and its answer sets no cookie";
        }
    }
    my $sets_none = sub ($what) { is $m->tx->res->headers->set_cookie, undef, "$what: no cookie" };
    eval { in_call( admin => sub ($c) { $c->written( 'program-setup', {}, sub { $c->csrf_token; die "as it should\n" } ) } ) };
    is $@, "as it should\n", 'a page that dies while it is written';
    $sets_none->('one that died');

    # Somebody may send the cookie of a browser along.
    my $res    = browser_get( admin => '/admin-dashboard' );
    my $cookie = join '; ', map { $_->name . '=' . $_->value } $browser{admin}->ua->cookie_jar->all->@*;
    ok $res->cookies->@* && $cookie, 'a browser has a cookie of a session';
    ok defined read_page( admin => 'admin-dashboard', {}, { Cookie => $cookie } ), 'which comes with the call';
    $sets_none->('with it');
};

# The step $step_slug of the workflow $slug, as $class.
sub step_as ( $db, $slug, $step_slug, $class ) {
    my $row = $db->query( 'SELECT s.* FROM workflow_steps s JOIN workflows w ON w.id = s.workflow_id WHERE w.slug = ? AND s.slug = ?', $slug, $step_slug )
        ->expand->hash;
    return $class->new( %$row, class => $class );
}

# What $who gets of $step, an open one or not, in $run or in one that is not saved.
sub read_step ( $who, $workflow_slug, $step_of, $params = {}, $data = {} ) {
    return in_call( $who, sub ($c) {
        return $c->written( $workflow_slug, $params, sub {
            my $workflow = $c->workflow($workflow_slug);
            my $runner   = $c->runner( remote_address => undef );
            my $run      = Registry::DAO::WorkflowRun->unsaved( $workflow, { %$data, $runner->server_owned( {} )->%* } );
            my $step     = $step_of->( $c->dao->db, $workflow );
            return Registry::WorkflowScreen::of_step( $c, $runner, $run, $step, template_data => $runner->page_data( $step, $run, $params ) );
        } );
    } );
}

subtest 'a step that writes while it reads is stopped' => sub {
    my $before = table_contents();
    my $writes = sub ( $db, $workflow ) { step_as( $db, 'program-setup', 'overview', 'Test::Registry::WritingStep' ) };
    is eval { read_step( admin => 'program-setup', $writes ); 1 }, undef, 'it dies';
    like $@, qr/read-only transaction/, 'because nothing can be stored';
    is_deeply table_contents(), $before, 'and nothing was';

    my $db   = $dao->connect_schema('sacp')->db;
    my $made = $writes->( $db, undef );
    ok $made->prepare_template_data( $db, undef ), 'the same step on another handle';
    is $db->query(q{DELETE FROM locations WHERE slug = 'made-while-reading'})->rows, 1, 'does store it';

    # The queue of decisions writes while it is prepared. It is closed, and asking for it is no error.
    for my $slug (qw( entitlement-decision page-editor program-creation makeup-booking )) {
        my $given = 'not asked';
        ok eval { $given = read_page( admin => $slug ); 1 }, "$slug is refused without an error" or diag $@;
        is $given, undef, 'and is not written';
    }
    {
        local $Registry::MCP::Stops::PAGE{'entitlement-decision'} = 1;
        is read_page( admin => 'entitlement-decision' ), undef, 'also when it is named a page: its step is closed';
    }
    is_deeply table_contents(), $before, 'nothing was stored';
};

subtest 'a run that is not saved cannot be' => sub {
    my $db       = $dao->connect_schema('sacp')->db;
    my $workflow = Registry::DAO::Workflow->find( $db, { slug => 'program-setup' } );
    my $run      = Registry::DAO::WorkflowRun->unsaved( $workflow, { note => 'kept' } );
    my $before   = table_contents();
    is $run->id, '00000000-0000-0000-0000-000000000000', 'it has the id of no row';
    is $run->workflow($db)->slug, 'program-setup', 'it is of its workflow';
    is eval { $run->update_data( $db, { note => 'changed' } ); 1 }, undef, 'update_data dies';
    like $@, qr/not found during update_data/, 'as for any run that is not there';
    is_deeply $run->data, { note => 'kept' }, 'its data is as it was';
    is_deeply( Registry::DAO::WorkflowRun->unsaved($workflow)->data, {}, 'without data it has none' );
    is_deeply table_contents(), $before, 'and nothing was stored';
};

# The words of the first element of the page that $selector finds, without the dates and the numbers that change with each run.
sub part_words ( $html, $selector ) {
    my $part = Mojo::DOM->new($html)->at($selector) // return "no $selector";
    return words( $part->to_string ) =~ s/\b((?:Session|Session program|Session room|Session offer)) \d+/$1 N/gr =~ s/\b\d{4}-\d\d-\d\d\b/DATE/gr;
}

my %shown = (
    dashboard => browser_get( admin    => '/admin-dashboard' )->text,
    runbook   => browser_get( platform => '/platform-runbook' )->text,
);

subtest 'the browser shows what it showed' => sub {
    is part_words( $shown{dashboard}, '#pending-requests-content' ),
        'RequestChildOffer Refund Quillfeather Minor Session offer N Approve or decline', 'the requests';
    is part_words( $shown{dashboard}, '#waitlist-content' ),
        'Spots are offered automatically as they free up, in queue order. Offers that go unanswered expire and pass to the next family. '
        . 'Session N Session program N • Session room N Zephyrine Quillfeather (place 1 in line) '
        . "Parent: Ottoline Brackenbury (ottoline.brackenbury\@family.test) Waiting Since DATE Contact Parent", 'the waitlist';
    is part_words( $shown{dashboard}, '#notifications-content' ),
        join( ' ', ('A place for Zephyrine Quillfeather Ottoline Brackenbury, there is news of Zephyrine Quillfeather. To: Ottoline Brackenbury Pending in_app') x 2 ),
        'the notifications';
    like part_words( $shown{dashboard}, 'main' ), qr/\AAdmin Dashboard Program management and oversight .* Waitlist Entries 1 .* Requests Waiting for You 1 pending .* Waitlist Management .* Recent Notifications /,
        'and around them the dashboard';
    is part_words( $shown{runbook}, '#runbook-queue tbody' ),
        'Peregrine Thistlewood peregrine.thistlewood@payer.test Registry Platform $250.00 $15.00 $0.00 completed — '
        . 'Peregrine Thistlewood peregrine.thistlewood@payer.test Connector sacp $250.00 $15.00 $0.00 completed —', 'the runbook';
    unlike $shown{$_}, qr/data-private/, "$_: nothing is marked" for sort keys %shown;
};


# As the browser writes it and as the connector gets it, one element is marked for each of these.
subtest 'who may see a child on a screen is marked' => sub {
    my $page = Mojo::DOM->new( $read{'admin-dashboard'}{admin}{html} );
    my %in   = ( 'waitlist' => '#waitlist-content ul', 'requests' => '#pending-requests-content tbody', 'notifications' => '#notifications-content' );
    for my $what ( sort keys %in ) {
        my $marks = $page->at( $in{$what} )->find('[data-private]');
        is $marks->size, 1, "$what: one element is marked";
        is "$marks->[0]", '<span data-private></span>', 'and it is empty';
    }
    is $page->find('[data-private]')->size, 3, 'and no other on the dashboard';
    is $page->find("#waitlist-content li, #pending-requests-content tbody tr, #notifications-content .item-card")->size, 0, 'no entry is there';
    my $around = part_words( "$page", 'main' );
    like $around, qr/\Q$_\E/, "there is: $_" for 'Waitlist Entries 1', 'Requests Waiting for You 1 pending', 'RequestChildOffer', 'Waitlist Management', 'Recent Notifications',
        'Spots are offered automatically';

    my $runbook = Mojo::DOM->new( $read{'platform-runbook'}{platform}{html} );
    my $rows    = $runbook->find('#runbook-queue tbody tr');
    is $rows->size, 2, 'the runbook has both payments';
    is $_->at('td')->content =~ s/\s+//gr, '<spandata-private></span>', 'each without its payer' for $rows->each;
    is $runbook->find('[data-private]')->size, 2, 'and nothing else is marked';
    like part_words( "$runbook", 'main' ), qr/Owed back to families \$30\.00 across 2 payments .* Family Tenant .* Connector sacp \$250\.00 \$15\.00/, 'with the figures';

    # With two of each there are two marks, but one for all notifications.
    my $db = $dao->connect_schema('sacp')->db;
    one_more_in_line( $db, 'the Second' );
    my $section = read_page( admin => 'admin-dashboard', { section => 'waitlist_management' } );
    is( Mojo::DOM->new($section)->find('ul > [data-private]')->size, 2, 'a second child in line is a second element' );
};

# A theme of the page made/page, whose components are of these classes and templates.
sub made_theme ( $text, $files, %component ) {
    return Registry::Theme->version( 1, make_theme(
        { 'pages/made/page.md' => $text, map { ( "components/$_.html.ep" => $files->{$_} ) } keys %$files },
        contracts  => q[{ 'made/page' => { title => 'Made', layout => 'app', components => { ] . join( ', ', map {"'$_' => {}"} sort keys %component ) . ' } } }',
        components => 'qw(' . join( ' ', map { $component{$_}[0] } sort keys %component ) . ')',
        besides    => join( '', map { component_class( $component{$_}->@* ) } sort keys %component ),
    ) );
}

# Templates and a page that only this test has.
my $templates = tempdir;
push $m->app->renderer->paths->@*, "$templates";
sub template ( $name, $text ) {
    $templates->child("read-probe/$name.html.ep")->tap( sub { $_->dirname->make_path } )->spew( $text, 'UTF-8' );
    return "read-probe/$name";
}

# The template or page $name, written for the connector, and as any other page.
sub for_connector ( $name, %with ) { return in_call( admin => sub ($c) { $c->written( 'program-setup', {}, sub { return { template => $name, %with } } ) } ) }
sub for_screen ( $name, %with ) { return in_call( admin => sub ($c) { $c->render_to_string( template => $name, format => 'html', %with ) . '' } ) }

subtest 'a private block is not run' => sub {
    my $dies = template( dies => "<p>Before</p>\n%= private_details begin\n<b>Zephyrine</b>\n% die qq(it ran\\n);\n% end\n<p>After</p>\n" );
    is words( for_connector($dies) ), 'Before After', 'for the connector a block that dies is not run';
    is eval { for_screen($dies); 1 }, undef, 'on a screen';
    like $@, qr/it ran/, 'it is, and dies';

    # What a block has in an attribute, in the title or in the head is no more written than its words.
    my $all = template( all => join "\n", '% layout "app";', '% title "Plain";', '<p>Around</p>', '%= private_details begin',
        '% title "Of Zephyrine";', '% content_for head => begin', '<meta name="description" content="Zephyrine">', '% end',
        '<b title="Zephyrine" aria-label="Zephyrine" data-child="Zephyrine">x</b><input value="Zephyrine">', '% end', '' );
    unlike for_connector($all), qr/zephyrine/i, 'nor is anything that it sets';
    my @there = for_screen($all) =~ /zephyrine/gi;
    is scalar @there, 6, 'which a screen has, everywhere';

    my $kept  = Registry::Theme->version( Registry::Theme->newest );
    my $theme = made_theme( "``` made-part\n```\n\n``` made-whole\n```\n",
        { 'made-part' => "<p>Part</p>\n%= private_details begin\n<%= \$word %>\n% end\n", 'made-whole' => "<p>Whole <%= \$word %></p>\n" },
        'made-part'  => [ 'MadeForTest::Read::Part',  name => q{'made-part'},  data => q{{ word => 'Zephyrine' }} ],
        'made-whole' => [ 'MadeForTest::Read::Whole', name => q{'made-whole'}, is_private => 1, data => q{$MadeForTest::Read::asked++ ? undef : { word => 'Ottoline' }},
            script => q{'/js/components/nav-sheet.js'} ],
    );
    $m->app->plugin( 'Registry::Plugin::Pages' => { theme => $theme } );
    no warnings 'once';
    my $html = for_connector('made/page');
    is $MadeForTest::Read::asked, undef, 'a component that is private is not asked for its data';
    is part_words( $html, 'main' ), 'Part', 'the other shows what is not private';
    is( Mojo::DOM->new($html)->at('main')->find('span[data-private]')->size, 2, 'and each has its mark' );
    is( Mojo::DOM->new($html)->at('main')->find('script')->size, 0, 'a private one has no script' );
    is part_words( for_screen('made/page'), 'main' ), 'Part Zephyrine Whole Ottoline', 'a screen has it all';
    is $MadeForTest::Read::asked, 1, 'and asks';
    $m->app->plugin( 'Registry::Plugin::Pages' => { theme => $kept } );
    is( Registry::Theme::Component->new->is_private, 0, 'a component that says nothing is not private' );
};


subtest 'no request can ask for it or against it' => sub {
    my @names = qw( registry.for_connector for_connector );
    my $as_it_was = sub ($html) { $html =~ s/(name="csrf-token" content=")[^"]*|(name="csrf_token" value=")[^"]*/$1 \/\/ $2/ger };

    # A route of this test's, ahead of /:workflow, that begins a session with all of that, and with a message for the next page.
    my $routes = $m->app->routes;
    my $before = $routes->children->@*;
    $routes->get('/session-probe')->to( cb => sub ($c) {
        $c->session( user_id => $members->{admin}->id, map { $_ => $c->param('value') } @names );
        $c->flash( error => "Of $NAMED{child}", success => "Of $NAMED{parent}", validation_errors => ["Of $NAMED{payer}"], map { $_ => 1 } @names );
        $c->render( text => 'begun' );
    } );
    unshift $routes->children->@*, splice $routes->children->@*, $before;

    for my $value ( 0, 1 ) {
        my %sent = map { $_ => $value } @names;
        my $plain = part_words( browser_get( admin => '/admin-dashboard' )->text, 'main' );
        my $query = join '&', map {"$_=$value"} @names;
        is part_words( browser_get( admin => "/admin-dashboard?$query", %sent, 'X-Registry-For-Connector' => $value )->text, 'main' ), $plain,
            "$value in the address and in headers: the browser's page is as it was";
        my $t = $browser{admin};
        $t->ua->max_redirects(0);
        $t->post_ok( '/admin-dashboard' => { Host => 'sacp.localhost' } => form => \%sent )->status_is(302);
        is part_words( browser_get( admin => $t->tx->res->headers->location )->text, 'main' ), $plain, "$value in a form: the same";

        my $signed = Test::Registry::Mojo->new( $m->app );
        $signed->get_ok( "/session-probe?value=$value" => { Host => 'sacp.localhost' } )->status_is(200);
        my $cookie = join '; ', map { $_->name . '=' . $_->value } $signed->ua->cookie_jar->all->@*;
        $signed->get_ok( '/admin-dashboard' => { Host => 'sacp.localhost' } )->status_is(200);
        is part_words( $signed->tx->res->text, 'main' ), $plain, "$value in a session: the same";

        $m->ua->once( start => sub ( $ua, $tx ) { $tx->req->url->query($query) } );
        my $html = read_page( admin => 'admin-dashboard', {}, { %sent, Cookie => $cookie, 'HX-Request' => 'true' } );
        is $as_it_was->($html), $as_it_was->( $read{'admin-dashboard'}{admin}{html_now} //= read_page( admin => 'admin-dashboard' ) ),
            "$value in all of them: the connector's page is as it was";

        # The message that waits in a session is a browser's.
        for my $slug (qw( user-creation offer-publishing )) {
            my $page = read_page( admin => $slug, {}, { Cookie => $cookie } );
            unlike $page, qr/$NAMES/i, "$slug: no message of the session is on it";
            unlike $page, qr/alert-error/, 'and none is announced';
        }
        $signed->get_ok( "/session-probe?value=$value" => { Host => 'sacp.localhost' } );
        $signed->get_ok( '/user-creation' => { Host => 'sacp.localhost' } )->content_like( qr/Of Zephyrine/, 'which the browser shows' );
    }

    # What the person asked for in the address of the call is no filter, and a filter is one.
    $m->ua->once( start => sub ( $ua, $tx ) { $tx->req->url->query('section=waitlist_management') } );
    ok( Mojo::DOM->new( read_page( admin => 'admin-dashboard' ) )->at('#home-programs'), 'the address of the call asks for no part of a page' );
    my %narrow = ( program_type => 'no-such-type' );
    $m->ua->once( start => sub ( $ua, $tx ) { $tx->req->url->query( {%narrow} ) } );
    my $all = read_page( admin => 'tenant-storefront' );
    unlike $all, qr/No programs match your filters/, 'nor for a filter';
    is( Mojo::DOM->new($all)->at('form.program-filters')->attr('action'), '/tenant-storefront', 'its form of filters has the address of the page' );
    like read_page( admin => 'tenant-storefront', \%narrow ), qr/No programs match your filters/, 'which a page of the theme is given like any other';
    is read_page( admin => 'admin-dashboard', { section => 'no-such-part' } ), undef, 'a part that is not there is refused';
    for my $bad ( { section => { '!=' => 'x' } }, { status => [1] }, { status => undef } ) {
        is eval { read_page( admin => 'admin-dashboard', $bad ); 1 }, undef, 'a filter that is no text';
        like $@, qr/the filter \w+ is no text/, 'is an error';
    }

    my %as = ( 'X-As-Tenant' => 'sacp' );
    like browser_get( platform => '/tenant-storefront', %as )->text, qr/<title>[^<]*Connector sacp/, 'an operator acts as another tenant in the browser';
    my $here = read_page( platform => 'tenant-storefront', {}, \%as );
    unlike $here, qr/Connector sacp/, 'and never here';
    is $as_it_was->($here), $as_it_was->( $read{'tenant-storefront'}{platform}{html} ), 'where the page is the one of this address';

    # Whatever was sent to the real address is not in the request that a page is written with, also when it was read before.
    is_deeply in_call( admin => sub ($c) {
        my $req = $c->req;
        $req->body_params->append( sent => 'in the form' );
        $req->params->append( sent => 'anywhere' );
        my %seen;
        $c->written( 'program-setup', { range => 'all' }, sub {
            %seen = ( param => $c->param('sent'), map { $_ => $req->$_->to_hash } qw( params body_params query_params ) );
            return undef;
        } );
        return { %seen, after => [ $req->body_params->param('sent'), $req->params->param('sent') ] };
    } ), { param => undef, params => { range => 'all' }, body_params => {}, query_params => { range => 'all' }, after => [ 'in the form', 'anywhere' ] },
        'a page has its filters, and nothing that was sent';

    # It is gone when the page is written, and when that died.
    my $left = sub ($c) { return [ grep {/for_connector|sessionless|\Alayout\z|\Atitle\z/} sort keys $c->stash->%* ] };
    is_deeply in_call( admin => sub ($c) { $c->page_html( $c->workflow('admin-dashboard') ); $left->($c) } ), [], 'nothing of it is left in the stash';
    is_deeply in_call( admin => sub ($c) { eval { $c->written( 'x', {}, sub { die "no\n" } ) }; $left->($c) } ), [], 'also when the writing died';
    is in_call( admin => sub ($c) {
        $c->page_html( $c->workflow('admin-dashboard') );
        return join ' ', $c->req->url->path, $c->req->params->to_string, $c->dao->db->query('SHOW default_transaction_read_only')->array->[0];
    } ), '/mcp  off', 'and the request is what it was, and can write again';

    my @places = map { $_->to_string } map { path($_)->list_tree->grep( sub { -f && $_->slurp =~ /for_connector/ } )->each } qw( lib templates themes );
    is_deeply [ sort @places ], [qw( lib/Registry.pm lib/Registry/Controller/Connector.pm lib/Registry/Plugin/Pages.pm )], 'the places that name it are the three';
};


# All that the connector could tell of a page: its HTML, which has every attribute and the title, and what the reader makes
# of it, with the entities and the signs of an address undone. Its own address and that of its answers are $path and $action.
sub all_told ( $html, $path, $action ) {
    my $read = Registry::MCP::PageText->read( $html, { own_path => "/$path", action => "/$action" } );
    my $all  = join "\n", $html, encode_json($read);
    return join "\n", $all, html_unescape($all), url_unescape($all);
}

subtest 'no open page or step names anybody' => sub {
    for my $slug (@PAGES) {
        unlike all_told( $read{$slug}{$_}{html}, $slug, $slug ), qr/$NAMES/i, "$slug as $_" for grep { $read{$slug}{$_}{html} } sort keys %WHO;
    }

    # Every step that Stops leaves open, in a run that has the family in all that a step might show by mistake.
    my %run_has = ( map( { ( "${_}_name" => $NAMED{child}, "${_}_email" => $NAMED{parent_mail} ) } qw( child parent payer family student guardian ) ),
        child => $NAMED{child}, parent => { name => $NAMED{parent}, email => $NAMED{parent_mail} } );
    my ( %is_open, %is_read );
    for my $who ( sort keys %WHO ) {
        my $db = $dao->connect_schema( $who eq 'platform' ? 'registry' : 'sacp' )->db;

        # Three steps of this workflow read the data of its latest run, whichever run they are asked for.
        Registry::DAO::Workflow->find( $db, { slug => 'program-location-assignment' } )->new_run( $db, { data => { %run_has, project_name => 'Chess' } } );
        for my $workflow ( Registry::DAO::Workflow->find( $db, {} ) ) {
            my $slug = $workflow->slug;
            my @open = grep { !$STOPS->reason( $db, $workflow, $_ ) } map { $workflow->get_step( $db, { slug => $_->{slug} } ) } $workflow->get_ordered_steps($db)->@*;
            next if !@open;
            $is_open{"$slug/$_"} = 1 for map { $_->slug } @open;
            next if !is_admitted( $who, $slug );
            for my $step (@open) {
                my $name = "$slug/" . $step->slug;

                # A page that is shown before there is a run is all that its first step has, and is read above.
                $is_read{$name} = 1;
                next if $read{$slug}{$who}{html} && $step->can('landing_data') && -f "templates/$slug/index.html.ep";
                my $html = read_step( $who, $slug, sub { $step }, {}, \%run_has );
                unlike all_told( $html, $slug, "$slug/00000000-0000-0000-0000-000000000000/" . $step->slug ), qr/$NAMES/i, "$name as $who";
            }
        }
    }
    cmp_ok scalar( keys %is_open ), '>=', 65, 'there are open steps';
    is_deeply [ sort keys %is_read ], [ sort keys %is_open ], 'and each was read by somebody';
};


subtest 'the two pages opened here name nobody' => sub {
    my %parts = (
        'admin-dashboard' => [ admin => {}, { section => 'pending_requests' }, { section => 'program_overview', range => 'all' },
            ( map { { section => 'waitlist_management',  status => $_ } } qw( all urgent offered waiting ) ),
            ( map { { section => 'recent_notifications', type   => $_ } } qw( all attendance waitlist message ) ) ],
        'platform-runbook' => [ platform => {} ],
    );
    is part_words( $shown{dashboard}, 'main' ) =~ /$_/ ? 1 : 0, 1, "the dashboard in the browser has $_"
        for 'Zephyrine Quillfeather', 'Ottoline Brackenbury', 'ottoline\.brackenbury@family\.test';
    like part_words( $shown{runbook}, 'main' ), qr/Peregrine Thistlewood peregrine\.thistlewood\@payer\.test/, 'and the runbook the payer';
    like $shown{dashboard}, qr/href="mailto:ottoline/, 'one of them in an attribute';

    # A second seat is offered to the first in line, for a day, and one more waits, so that no list is empty.
    my $db = $dao->connect_schema('sacp')->db;
    one_more_in_line( $db, 'the Third' );
    $db->query( 'UPDATE resources SET capacity = 2 WHERE id = ?', $family{sacp}{session}->id );
    ok( Registry::DAO::WaitlistEntry->offer_next( $db, $family{sacp}{session}->id ), 'a child in line has an offer' );

    for my $slug ( sort keys %parts ) {
        my ( $who, @filters ) = $parts{$slug}->@*;
        for my $filter (@filters) {
            my $what = join ' ', $slug, map {"$_=$filter->{$_}"} sort keys %$filter;
            my $html = read_page( $who, $slug, $filter );
            ok length $html, "$what is written";
            unlike all_told( $html, $slug, $slug ), qr/$NAMES/i, 'and names nobody';
            next if !$filter->{section} || $filter->{section} eq 'program_overview';
            my $shown = browser_get( $who, "/$slug/" . ( $shown{run} //= ( $shown{dashboard} =~ m{/admin-dashboard/([0-9a-f-]{36})/} )[0] ) . '/dashboard-overview?' . join '&', map {"$_=$filter->{$_}"} sort keys %$filter )->text;
            my $has = $shown =~ /$NAMES/i ? 1 : 0;
            is $html =~ /data-private/ ? 1 : 0, $has, 'it is marked where the browser names somebody';

            # A list of one type of notification is empty: the filter compares the type in a way that the database refuses.
            is $has, 1, 'as it does here' if ( $filter->{type} // 'all' ) eq 'all';
        }
    }
};

subtest 'an error is told in words' => sub {
    my $db = $dao->db;

    # Terms that the platform cannot have written: the checks of the database are gone for the rest of this test.
    $db->query( 'ALTER TABLE registry.offer_version_payment_plans DROP CONSTRAINT offer_version_payment_plans_fraction_check,
        DROP CONSTRAINT offer_version_payment_plans_fraction_matches_kind' );
    $db->query('ALTER TABLE registry.offer_version_payment_plans DISABLE TRIGGER USER');
    $db->query( q{UPDATE registry.offer_version_payment_plans p SET fraction = 0.00125 FROM registry.entitlements e
        WHERE e.offer_version_id = p.offer_version_id AND e.holder_tenant_id = ? AND p.fraction IS NOT NULL}, $members->{tenant}->id );

    # And a tenant whose tables are not there.
    Registry::DAO::Tenant->create( $db, { name => 'Half There', slug => 'half_there' } );
    $db->query('CREATE SCHEMA half_there');

    my $raw = qr/\.pm\b| line \d|\bSELECT\b|\bFROM \S+\.|ERROR:|DBD::/;
    for my $slug (qw( platform-revenue platform-tenants platform-runbook )) {
        my %html = ( 'the browser' => browser_get( platform => "/$slug" )->text );
        @logged = ();
        $html{'the connector'} = read_page( platform => $slug );
        for my $where ( sort keys %html ) {
            my $words = part_words( $html{$where}, 'main' );
            unlike $html{$where}, $raw, "$slug: no error as Perl or the database gave it, in $where";
            like $words, qr/unreadable terms.*has more than 4 decimal places/, 'it says that the terms cannot be read, and why' if $slug eq 'platform-revenue';
            like $words, qr/platform terms are unreadable: .*has more than 4 decimal places/, 'it says that the terms cannot be read, and why' if $slug eq 'platform-tenants';
            like $words, qr/schema is incomplete: some of its tables are missing/, 'and which tables' if $slug eq 'platform-tenants';
            like $words, qr/half_there: its payments cannot be read/, 'it says whose payments cannot be read' if $slug eq 'platform-runbook';
        }
        my $told = join "\n", @logged;
        like $told, qr/^warn: .*tenant sacp: .*4 decimal places.* at \S+PlatformTerms\.pm line \d/m, 'the log has the error whole' if $slug ne 'platform-runbook';
        like $told, qr/^warn: .*tenant half_there: .*ERROR:/m, 'the log has what the database said' if $slug ne 'platform-revenue';
    }

    # The words of the module itself are told, and nobody else's.
    my $in_words = \&Registry::PriceOps::PlatformTerms::error_in_words;
    is $in_words->("No refund policy on offer version 'x'.\n"), "No refund policy on offer version 'x'.", 'a sentence';
    is $in_words->("Revenue-share percentage 'x' is not numeric for y - check it. at /a b/C.pm line 7, <DATA> line 3.\n"),
        "Revenue-share percentage 'x' is not numeric for y - check it.", 'one with a file and a line, without them';
    is $in_words->($_), 'Registry could not read them.', 'another error is not told'
        for "DBD::Pg::db selectall failed: ERROR: no\nLINE 1: SELECT 1", 'Malformed JSON: at line 0, offset 3 at x.pm line 4.';
};

done_testing;
