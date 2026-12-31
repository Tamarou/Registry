#!/usr/bin/env perl
# ABOUTME: Tests list_workflows and read_page at /mcp: which workflows a person is told of, and what they read of a page.
# ABOUTME: Whoever may not read one is told why in a sentence, with a link, and gets nothing of the page or of an error.
use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use Test::Mojo;
use Test::More;
use DateTime;
use Mojo::JSON qw( encode_json );
use Test::Registry::Connector qw( connector_tenant connected_client mcp tool_names );
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( import_all_workflows own_run_right );
use Test::Registry::Metering qw( events_for );
use Test::Registry::Mojo;
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::SoloVersion qw( accept_solo );
use Registry;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;
use Registry::MCP::Stops;
use Registry::MCP::Workflows;
use Registry::Middleware::RateLimit;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw( output failure_output todo_output );

local $ENV{REGISTRY_BASE_DOMAINS}        = 'localhost';
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;

# The platform, and a tenant that has every workflow.
import_all_workflows($dao);
my $members = connector_tenant( $dao, 'sacp' );
import_all_workflows( $dao->connect_schema('sacp'), rights => 0 );
accept_solo( $dao, $members->{tenant} );
my $alex  = Registry::DAO::Tenant->platform( $dao->db )->primary_user( $dao->db );
my $db    = $dao->connect_schema('sacp')->db;
my $BOTH  = 'registry:pages registry:read';
my $here  = 'http://sacp.localhost';
my $there = 'http://localhost';

# Two programs on sale, each of a type and at a location of its own. The second has a long text.
my $LONG = join ' ', map { "Paragraph $_ has the words lantern$_ and kettle$_." } 1 .. 900;
{
    my $n = 0;
    for my $of ( [ 'Clay Club', 'afterschool', 'We build with clay.' ], [ 'Kite Camp', 'summer-camp', $LONG ] ) {
        my ( $name, $type, $notes ) = @$of;
        my $project = Test::Registry::Fixtures::create_project( $db, { name => $name, slug => lc( $name =~ s/ /-/gr ), notes => $notes, program_type_slug => $type } );
        my $day     = DateTime->now( time_zone => 'America/New_York' )->add( days => 5 + $n++ )->ymd;
        my $session = make_session( $db, name => "$name session", project_id => $project->id, days => [$day], capacity => 5 );
        session_offer( $db, $session );
    }
}

sub fresh () { my $t = Test::Registry::Mojo->new('Registry'); $t->ua->max_redirects(0); return $t }
sub connect_as ( $user, $host = 'sacp.localhost', $scope = $BOTH ) { return connected_client( fresh(), $host, $user, $scope ) }

# As claude.ai asks: without a cookie or the token of a form.
my $m = Test::Mojo->new( fresh()->app );
$m->ua->max_redirects(0);
my @logged;
$m->app->log->unsubscribe('message');
$m->app->log->level('info');
$m->app->log->on( message => sub ( $log, $level, @lines ) { push @logged, "$level: @lines" } );

my %WHO = (
    ( map { $_ => { host => 'sacp.localhost', token => connect_as( $members->{$_} )->{access_token} } } qw( admin staff ) ),
    platform => { host => 'localhost', token => connect_as( $alex, 'localhost' )->{access_token} },
);
sub call ( $who, $tool, $args = {} ) { return mcp( $m, $WHO{$who}->@{qw( host token )}, 'tools/call', { name => $tool, arguments => $args } ) }

# What a tool gives $who.
sub given ( $who, $tool, $args = {} ) {
    my $r = call( $who, $tool, $args );
    ok $r->{result} && !$r->{result}{isError}, "$who: $tool answers" or diag encode_json($r);
    return $r->{result}{structuredContent};
}

# The sentence with which a tool refuses $who, which is all that there is in the answer.
sub refusal ( $who, $tool, $args = {} ) {
    my $r = call( $who, $tool, $args );
    is $m->tx->res->code, 200, "$who: the refusal is an answer";
    ok $r->{result}{isError}, 'and says that it is one' or diag encode_json($r);
    ok !$r->{result}{structuredContent}, 'with nothing besides';
    is scalar $r->{result}{content}->@*, 1, 'its text';
    return $r->{result}{content}[0]{text};
}

subtest 'an old connection keeps the ten tools and no more' => sub {
    my @ten = sort qw( tenant_overview revenue_summary outstanding_instalments booked_revenue capacity_and_pricing
        list_programs get_program enrollment_trends waitlists upcoming_events );
    is_deeply [ sort @{ tool_names() } ], \@ten, 'the tools of figures are ten';

    my $old   = connect_as( $members->{admin}, 'sacp.localhost', undef );
    my $has   = sub ( $token, $when ) {
        my $names = [ sort map { $_->{name} } mcp( $m, 'sacp.localhost', $token, 'tools/list' )->{result}{tools}->@* ];
        is_deeply $names, \@ten, "$when: it is offered the ten";
        for my $call ( [ 'read_page', { page => 'admin-dashboard' } ], [ 'list_workflows', {} ] ) {
            my $r = mcp( $m, 'sacp.localhost', $token, 'tools/call', { name => $call->[0], arguments => $call->[1] } );
            is $m->tx->res->code, 403, "$when: $call->[0] is refused";
            is $r->{error}{message}, 'Insufficient scope', 'for its scope';
            my $challenge = $m->tx->res->headers->www_authenticate;
            like $challenge, qr/error="insufficient_scope"/, 'which the app is told';
            like $challenge, qr/scope="[^"]*\bregistry:read\b[^"]*"/, 'with all that it would have to ask for,' ;
            like $challenge, qr/scope="[^"]*\bregistry:pages\b[^"]*"/, 'the new scope too';
            unlike $m->tx->res->body, qr/Admin Dashboard/, 'and nothing of the page is there';
        }
    };
    $has->( $old->{access_token}, 'before its renewal' );

    # What an app asks for as it renews changes nothing.
    my $t = fresh();
    $t->post_ok( '/oauth/token' => { Host => 'sacp.localhost' } => form => {
        grant_type => 'refresh_token', refresh_token => $old->{refresh_token}, client_id => $old->{client_id}, scope => $BOTH } )
        ->status_is(200)->json_is( '/scope' => 'registry:read' );
    $has->( $t->tx->res->json('/access_token'), 'after it' );

    my $new = [ sort map { $_->{name} } mcp( $m, $WHO{admin}->@{qw( host token )}, 'tools/list' )->{result}{tools}->@* ];
    is_deeply $new, [ sort @ten, qw( list_workflows read_page run_status ) ], 'a new connection that reads has three more';

    my $writer = connected_client( fresh(), 'sacp.localhost', $members->{admin}, "$BOTH registry:write", 'write' )->{access_token};
    my $writes = [ sort map { $_->{name} } mcp( $m, 'sacp.localhost', $writer, 'tools/list' )->{result}{tools}->@* ];
    is_deeply $writes, [ sort @ten, qw( list_workflows read_page run_status start_run submit_step ) ], 'and one that makes changes has five';
};

# What list_workflows says to $who, by slug.
sub told ($who) { return { map { $_->{slug} => $_ } given( $who, 'list_workflows' )->{workflows}->@* } }

subtest 'each person is told of what they may use' => sub {
    my %of  = map { $_ => told($_) } sort keys %WHO;
    my $say = sub ($told) {
        return { map { $_ => join ' ', ( $told->{$_}{is_page} ? 'page' : () ), ( $told->{$_}{is_task} ? 'task' : () ),
            $told->{$_}{stops_at} ? "stops at $told->{$_}{stops_at}{step} for $told->{$_}{stops_at}{reason}" : () } keys %$told };
    };
    my %staff = (
        'admin-dashboard'             => 'page',
        'location-management'         => 'task stops at select-contact for access',
        'program-location-assignment' => 'task',
        'program-setup'               => 'page task',
        'program-type-management'     => 'task',
        'tenant-storefront'           => 'page',
        'user-creation'               => 'page task stops at complete for access',
    );
    my %admin = ( %staff, map { $_ => 'task' } qw( in-studio-class-setup in-studio-schedule offer-withdrawal program-creation session-setup ) );
    $admin{'offer-publishing'} = 'page task';
    is_deeply $say->( $of{staff} ), \%staff, 'staff: pages, tasks and where each stops';
    is_deeply $say->( $of{admin} ), \%admin, 'an admin has these besides';
    is_deeply $say->( $of{platform} ), { %admin, map { $_ => 'page' } 'registry-storefront', map {"platform-$_"} qw( dashboard tenants revenue usage runbook settings ) },
        'and the admin of the platform its own pages';

    my $people = $of{staff}{'user-creation'};
    is_deeply [ sort keys %$people ], [qw( description is_page is_task name slug stops_at )], 'each says these';
    is $people->{name}, 'People', 'its name, which is that of the menu';
    is $people->{description}, 'See your staff and admins, and add a person.', 'and its description';
    my %menu = map { $_->{slug} => $_->{label} } map { Registry::DAO::Workflow->home_of( $dao->db, $_ )->{menu}->@* } qw( admin-dashboard platform-dashboard );
    for my $workflow ( sort { $a->{slug} cmp $b->{slug} } values $of{platform}->%* ) {
        my ( $slug, $says ) = $workflow->@{qw( slug description )};
        is $workflow->{name}, $menu{$slug}, "$slug has the name of the menu" if $menu{$slug};
        like $says, qr/\A[A-Z][^.]*\.\z/, "$slug is described in one sentence";
        unlike $says, qr/workflow|callcc|semantics|occurrence|record\b|step\b|--/i, 'in plain words';
    }
    # The menu calls this one Payments, for its page. What is started there is an offer.
    is $of{admin}{'offer-publishing'}{description}, 'Publish an offer, with what it sells, its price and its terms; its page shows your Stripe account and the offers there are.', 'one whose page is about something else says what a run of it does';
    is $of{admin}{'offer-publishing'}{name}, 'Payments', 'under the name of the menu';
    is $db->query(q{SELECT description FROM workflows WHERE slug = 'offer-publishing'})->array->[0], 'Connect your Stripe account, and publish the prices and terms that families buy.', 'and the stored words are as they were';

    call( admin => 'list_workflows' );
    like $m->tx->res->body, qr/"is_page":true,"is_task":false/, 'is_page and is_task are true or false';
    is_deeply [ map { $_->{name} } given( admin => 'list_workflows' )->{workflows}->@* ],
        [ sort map { $_->{name} } values $of{admin}->%* ], 'they are in the order of their names';
    ok !( grep { $_->{description} =~ /\A\s|\s\z/ } values $of{admin}->%* ), 'no description begins or ends with a blank';

    # The gate admits an admin to these, and they are closed from their first step.
    ok Registry::DAO::Workflow->find( $db, { slug => $_ } ) && !$of{admin}{$_}, "$_ is not there" for qw( entitlement-decision page-editor workflow-creation makeup-booking );

    # What somebody in the tenant built is closed, whatever it is made of, and so is one whose step is of no class that there is.
    my $own = Registry::DAO::Workflow->create( $db, { slug => 'our-own', name => 'Our own', roles => ['admin'] } );
    own_run_right( $db, $own );
    $own->add_step( $db, { slug => 'one', description => 'One', class => 'Registry::DAO::WorkflowSteps::ProgramTypeList' } );
    $db->query( q{UPDATE workflow_steps SET class = 'Registry::DAO::WorkflowSteps::Gone' WHERE slug = 'program-type-selection'
        AND workflow_id = (SELECT id FROM workflows WHERE slug = 'program-creation')} );
    @logged = ();
    my $told = told('admin');
    ok !$told->{'our-own'}, 'one that the tenant built is not there';
    ok !$told->{'program-creation'}, 'nor one that cannot be read';
    is keys %$told, keys( %admin ) - 1, 'and the others are';
    like join( "\n", @logged ), qr/^error: mcp list_workflows: program-creation: .*Gone/m, 'the log has why';
    $db->query( q{UPDATE workflow_steps SET class = 'Registry::DAO::WorkflowSteps::ProgramTypeSelection' WHERE class LIKE '%::Gone'} );
};

subtest 'the list costs the same however many workflows there are' => sub {
    my ( $queries, $connections );
    my $ask = sub ($who) {
        my ( $query, $connect ) = ( \&Mojo::Pg::Database::query, \&DBI::connect );
        ( $queries, $connections ) = ( 0, 0 );
        no warnings 'redefine';
        local *Mojo::Pg::Database::query = sub { $queries++;     goto &$query };
        local *DBI::connect              = sub { $connections++; goto &$connect };
        return scalar given( $who => 'list_workflows' )->{workflows}->@*;
    };
    for my $of ( [ platform => 20 ], [ admin => 13 ], [ staff => 7 ] ) {
        my ( $who, $many ) = @$of;
        is $ask->($who), $many, "$who: $many workflows";
        cmp_ok $queries, '<=', 30, "for at most 30 queries" or diag $queries;
        cmp_ok $connections, '<=', 25, 'on at most 25 connections' or diag $connections;
    }

    # Those that a tenant built are looked through too.
    $ask->('admin');
    my $before = $queries;
    for my $n ( 1 .. 5 ) {
        my $own = Registry::DAO::Workflow->create( $db, { slug => "one-more-$n", name => "One more $n", roles => ['admin'] } );
        own_run_right( $db, $own );
        $own->add_step( $db, { slug => $_, description => $_, class => 'Registry::DAO::WorkflowSteps::ProgramTypeList' } ) for qw( one two three );
    }
    $ask->('admin');
    is $queries, $before, 'five more with three steps each cost no query';
};

subtest 'a page is read with its filters and in parts' => sub {
    my $page = given( admin => 'read_page', { page => 'admin-dashboard' } );
    is_deeply [ sort keys %$page ], [qw( filters page panels part parts text )], 'a page is these';
    like $page->{text}, qr/^# Admin Dashboard$/m, 'its text';
    is_deeply [ @$page{qw( page part parts )} ], [ 'admin-dashboard', 1, 1 ], 'its name and its one part';
    is_deeply $page->{filters}, [], 'it has no filters';
    ok scalar( grep { $_->{name} eq 'Todays Events' || $_->{name} =~ /Events/ } $page->{panels}->@* ), 'its panels, by name' or diag encode_json( $page->{panels} );

    my $home = given( platform => 'read_page', { page => 'platform-dashboard' } );
    ok scalar( grep { ( $_->{page} // '' ) eq 'platform-tenants' } $home->{panels}->@* ), 'a panel that is a page says which' or diag encode_json( $home->{panels} );

    # The storefront has two lists to filter by, and a text of more than one part.
    my $all = given( admin => 'read_page', { page => 'tenant-storefront' } );
    my %by  = map { $_->{name} => $_ } $all->{filters}->@*;
    is_deeply [ sort keys %by ], [qw( location program_type )], 'the storefront has two filters';
    my ($clay) = grep { $_->{value} eq 'afterschool' } $by{program_type}{choices}->@*;
    ok $clay, 'with the types on sale' or diag encode_json( $all->{filters} );
    is $by{program_type}{value}, '', 'and none is chosen';

    cmp_ok $all->{parts}, '>', 1, 'it is long';
    my @parts = ( $all, map { given( admin => 'read_page', { page => 'tenant-storefront', part => $_ } ) } 2 .. $all->{parts} );
    is_deeply [ map { $_->{part} } @parts ], [ 1 .. $all->{parts} ], 'each part says which it is';
    ok !( grep { length $_->{text} > 20_000 } @parts ), 'none is longer than a part may be';
    my $whole = join ' ', map { $_->{text} } @parts;
    is scalar( grep { $whole !~ /lantern$_ and kettle$_\./ } 1 .. 900 ), 0, 'and together they are the page';
    ok $all->{filters} && $all->{panels}, 'the first has the filters and panels';
    is_deeply [ map { sort keys %$_ } @parts[ 1 .. $#parts ] ], [ ( qw( page part parts text ) ) x $#parts ], 'the others do not repeat them';
    is refusal( admin => 'read_page', { page => 'tenant-storefront', part => $all->{parts} + 1 } ),
        sprintf( 'The page "tenant-storefront" has %d parts, and no part %d.', $all->{parts}, $all->{parts} + 1 ), 'one more is refused';
    is refusal( admin => 'read_page', { page => 'admin-dashboard', part => 2 } ), 'The page "admin-dashboard" has 1 part, and no part 2.', 'also of a short page';

    my $filtered = given( admin => 'read_page', { page => 'tenant-storefront', filters => { program_type => 'afterschool' } } );
    like $filtered->{text}, qr/Clay Club/, 'a filter leaves what it asks for';
    unlike $filtered->{text}, qr/Kite Camp|lantern/, 'and nothing else';
    is $filtered->{parts}, 1, 'in fewer parts';
    is_deeply [ map { $_->{value} } grep { $_->{name} eq 'program_type' } $filtered->{filters}->@* ], ['afterschool'], 'the filter says what is chosen';
    is_deeply given( admin => 'read_page', { page => 'tenant-storefront', filters => { program_type => '' } } ), $all, 'its first choice is all of them';

    is refusal( admin => 'read_page', { page => 'tenant-storefront', filters => { program_type => 'afterschool', colour => 'red', date_from => '2030-01-01' } } ),
        'The page "tenant-storefront" has no filter "colour" or "date_from". Its filters are: "location", "program_type".', 'filters that it does not offer are refused by name';
    is refusal( admin => 'read_page', { page => 'admin-dashboard', filters => { section => $_ } } ),
        'The page "admin-dashboard" has no filter "section". It has none.', "also one that its code would know, with $_" for qw( waitlist_management no-such-part );
    my $wrong = refusal( admin => 'read_page', { page => 'tenant-storefront', filters => { program_type => 'After School' } } );
    like $wrong, qr/\A"After School" is not a choice of the filter "program_type"\. Its choices are: /, 'a choice that there is not is refused too, and not an empty page';
    like $wrong, qr/"afterschool" \(/, 'with those that there are';

    for my $bad ( { filter => { program_type => 'x' } }, { part => 0 }, { filters => { location => ['x'] } }, { filters => 'x' } ) {
        my $r = call( admin => 'read_page', { page => 'tenant-storefront', %$bad } );
        is $r->{error}{code}, -32602, 'refused by the schema: ' . encode_json($bad);
    }
    is call( admin => 'list_workflows', { page => 'x' } )->{error}{code}, -32602, 'list_workflows takes nothing';
};

subtest 'an answer does not grow with the choices of a filter' => sub {
    # As many places as a large tenant could have, each with a program on sale.
    my $tx = $db->begin;
    for my $n ( 1 .. 120 ) {
        my $session = make_session( $db, name => "Place $n", days => [ DateTime->now( time_zone => 'America/New_York' )->add( days => 20 )->ymd ], capacity => 5 );
        session_offer( $db, $session );
    }
    $tx->commit;
    my $page = given( admin => 'read_page', { page => 'tenant-storefront' } );
    my ($at) = grep { $_->{name} eq 'location' } $page->{filters}->@*;
    is scalar $at->{choices}->@*, 100, 'a filter gives a hundred choices';
    is $at->{choices_left_out}, 23, 'and says how many there are besides';    # 122 places, and all of them
    my ($type) = grep { $_->{name} eq 'program_type' } $page->{filters}->@*;
    ok !exists $type->{choices_left_out}, 'one with fewer says nothing of it';

    my %is_given = map { $_->{value} => 1 } $at->{choices}->@*;
    my ($other)  = grep { !$is_given{ $_->{id} } } $db->query(q{SELECT id, name FROM locations WHERE name LIKE 'Session room%'})->hashes->each;
    my $there    = given( admin => 'read_page', { page => 'tenant-storefront', filters => { location => $other->{id} } } );
    like $there->{text}, qr/\Q$other->{name}\E/, 'a choice that was left out can be asked for';
    is scalar( () = $there->{text} =~ /Session room/g ), 1, 'and filters';
    ($at) = grep { $_->{name} eq 'location' } $there->{filters}->@*;
    is $at->{value}, $other->{id}, 'and is said to be chosen';

    my $wrong = refusal( admin => 'read_page', { page => 'tenant-storefront', filters => { location => 'nowhere' } } );
    is scalar( () = $wrong =~ /Session room/g ), 99, 'a refusal has no more of them';
    like $wrong, qr/, and 23 more\.\z/, 'and says how many there are besides';
};

subtest 'a page with filters is written once' => sub {
    my $written = 0;
    my $count   = $m->app->hook( before_render => sub ( $c, $args ) { $written++ if ( $args->{template} // '' ) =~ m{\A(?:tenant-storefront/program-listing|admin-dashboard/waitlist_management)\z} } );
    my $times   = sub ($code) { $written = 0; $code->(); return $written };
    is $times->( sub { given( admin => 'read_page', { page => 'tenant-storefront' } ) } ), 1, 'without filters';
    is $times->( sub { given( admin => 'read_page', { page => 'tenant-storefront', filters => { program_type => 'afterschool' } } ) } ), 1, 'and with one that it offers';
    is $times->( sub { refusal( admin => 'read_page', { page => 'tenant-storefront', filters => { program_type => 'x' } } ) } ), 1, 'or does not';
    is $times->( sub { refusal( admin => 'read_page', { page => 'admin-dashboard', filters => { section => 'waitlist_management' } } ) } ), 2,
        'a page that with one shows no filters is asked again without, what it offers';
    $m->app->plugins->unsubscribe( before_render => $count );
};

subtest 'a closed page gives its reason and a link and no text' => sub {
    my $closed = sub ( $who, $slug, $words, $name ) {
        my $at  = $who eq 'platform' ? $there : $here;
        my $was = scalar events_for( $dao->db, meter_key => 'connector_tool_calls' )->@*;
        is refusal( $who, 'read_page', { page => $slug } ), "$words: $at/$slug", "$slug, $who: $name";
        is scalar events_for( $dao->db, meter_key => 'connector_tool_calls' )->@*, $was, 'and it is not metered';
    };
    my $cannot = sub ( $slug, $why ) { return qq{The page "$slug" cannot be read here, because $why. It can be opened in Registry} };
    my %why = (
        money     => 'it charges money or pays it back',
        access    => 'it gives somebody access',
        agreement => 'somebody agrees to terms there',
        people    => 'it shows details of children, families or customers',
        'not yet' => 'Registry has not opened it to connected apps',
    );
    $closed->( platform => 'platform-fee-refund-exception', $cannot->( 'platform-fee-refund-exception', $why{money} ), 'money' );
    $closed->( admin    => 'entitlement-decision', $cannot->( 'entitlement-decision', $why{people} ), 'people' );
    $closed->( admin    => 'page-editor', $cannot->( 'page-editor', $why{'not yet'} ), 'not yet' );
    $closed->( admin    => 'our-own', $cannot->( 'our-own', $why{'not yet'} ), 'what the tenant built' );
    $closed->( admin    => 'program-creation', $cannot->( 'program-creation', 'it is a task and not a page' ), 'a task' );

    # No first step that is shipped is closed for the other two.
    for my $reason ( sort keys %why ) {
        local $Registry::MCP::Stops::BASE_STEP{'workflow-creation/landing'} = $reason;
        $closed->( admin => 'workflow-creation', $cannot->( 'workflow-creation', $why{$reason} ), $reason );
    }

    # What the gate refuses says no more than a browser does: whoever may not open a page is not told whether there is one.
    my $none = sub ($slug) { return qq{There is no page "$slug" that you can open here. list_workflows has those that there are. What you can open in Registry begins at $here/admin-dashboard} };
    for my $of ( [ staff => 'offer-publishing' ], [ admin => 'no-such-page' ], [ admin => 'attendance-check' ] ) {
        my ( $who, $slug ) = @$of;
        is refusal( $who, 'read_page', { page => $slug } ), $none->($slug), "$slug, $who: there is none for them";
    }
    is refusal( admin => 'read_page', { page => $_->[0] } ), $none->( $_->[1] ), 'nor for a name that is none'
        for [ '/admin-dashboard', '/admin-dashboard' ], [ "a\0b\n\"c\x{202e}d", 'ab cd' ],
            [ "e\x{3164}\x{034f}\x{fe0f}\x{e0101}\x{200d}\x{00ad}\x{115f}\x{2800}\x{e0041}f", 'ef' ], [ "\x{200b}" x 200 . 'g', 'g' ], [ '', '' ], [ 'Ü' x 5_000, 'Ü' x 100 . '…' ];

    # A tenant that takes a page away, or whose plan loses it, does so for the next call.
    my $reads = sub { return given( admin => 'read_page', { page => 'program-setup' } )->{text} };
    like $reads->(), qr/\S/, 'program-setup is read';
    $db->query(q{UPDATE workflows SET disabled_at = now() WHERE slug = 'program-setup'});
    is refusal( admin => 'read_page', { page => 'program-setup' } ), "The page \"program-setup\" is not included in this tenant's plan, or has been switched off: $here/program-setup", 'and refused once it is switched off';
    ok !told('admin')->{'program-setup'}, 'nor is it in the list';
    $db->query(q{UPDATE workflows SET disabled_at = NULL, slug = 'removed' WHERE slug = 'program-setup'});
    is refusal( admin => 'read_page', { page => 'program-setup' } ), $none->('program-setup'), 'or is gone';
    $db->query(q{UPDATE workflows SET slug = 'program-setup' WHERE slug = 'removed'});
    like $reads->(), qr/\S/, 'and is read again when it is back';
};

subtest 'an error is a sentence with the link, and stays in the log' => sub {
    $db->query('ALTER TABLE sacp.offer_versions RENAME TO out_of_reach');
    @logged = ();
    is refusal( admin => 'read_page', { page => 'tenant-storefront' } ),
        "Something went wrong as Registry wrote the page \"tenant-storefront\", so it cannot be read here now. It can be opened in Registry: $here/tenant-storefront", 'it is told in words';
    unlike $m->tx->res->body, qr/ERROR|relation|offer_versions|DBD|\.pm|line \d/, 'and nothing of the error is';
    $db->query('ALTER TABLE sacp.out_of_reach RENAME TO offer_versions');
    my @error = grep { /^error: / } @logged;
    is scalar @error, 1, 'one line of the log';
    like $error[0], qr/\Aerror: mcp read_page: tenant-storefront: .*offer_versions.* does not exist/s, 'has it whole';
    like join( "\n", @logged ), qr/mcp tool=read_page .* outcome=refused/, 'and the call is logged as refused';
    given( admin => 'read_page', { page => 'tenant-storefront' } );
};

subtest 'over the limit the answer is a sentence' => sub {
    local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 0;
    local $Registry::Middleware::RateLimit::WINDOW_SECONDS      = 24 * 3600;
    local $Registry::Middleware::RateLimit::AUTHENTICATED_LIMIT = 3;
    my $t    = Test::Mojo->new( fresh()->app );    # its own counters
    my $read = sub ($who) { return mcp( $t, $WHO{$who}->@{qw( host token )}, 'tools/call', { name => 'read_page', arguments => { page => 'admin-dashboard' } } ) };
    my $rows = sub { return [ $db->query('SELECT count(*) FROM workflow_runs')->array->[0], scalar events_for( $dao->db, meter_key => 'connector_tool_calls' )->@* ] };

    my ( $runs, $uses ) = $rows->()->@*;
    like $read->('admin')->{result}{structuredContent}{text}, qr/Admin Dashboard/, 'the page is read' for 1 .. 3;
    is_deeply $rows->(), [ $runs, $uses + 3 ], 'which begins no run and is metered';

    my $over = $read->('admin');
    is $t->tx->res->code, 429, 'and then it is not';
    cmp_ok $t->tx->res->headers->header('Retry-After'), '>', 0, 'Retry-After says for how long';
    is $over->{error}, 'Rate limit exceeded. Please try again later.', 'in a sentence';
    is_deeply [ sort keys %$over ], [qw( error retry_after )], 'with nothing of the page';
    is_deeply $rows->(), [ $runs, $uses + 3 ], 'no run is begun, and it is not metered';

    like $read->('staff')->{result}{structuredContent}{text}, qr/Admin Dashboard/, 'another person is still answered';

    # Everybody waits while a page is written, so pages have a limit of their own, long before that of all calls.
    local $Registry::Middleware::RateLimit::AUTHENTICATED_LIMIT = 300;
    $t = Test::Mojo->new( fresh()->app );
    ok !$read->('admin')->{result}{isError}, "page $_ of a minute is read" for 1 .. 30;
    my $before = $rows->();
    my $many   = $read->('admin');
    is $t->tx->res->code, 200, 'one more is answered';
    ok $many->{result}{isError}, 'and refused';
    like $many->{result}{content}[0]{text}, qr/\AThat is more than 30 calls a minute for pages and tasks\. Please try again in [1-9]\d* seconds\.\z/, 'in a sentence that says when';
    ok !$many->{result}{structuredContent}, 'with nothing of the page';
    is_deeply $rows->(), $before, 'no run is begun, and it is not metered';
    my $overview = mcp( $t, $WHO{admin}->@{qw( host token )}, 'tools/call', { name => 'tenant_overview', arguments => {} } );
    ok $overview->{result} && !$overview->{result}{isError}, 'the other tools still answer';

    # The list of them is of the same allowance.
    my $list = sub ($who) { return mcp( $t, $WHO{$who}->@{qw( host token )}, 'tools/call', { name => 'list_workflows', arguments => {} } )->{result} };
    my $told = $list->('admin');
    ok $told->{isError}, 'the list is refused too';
    like $told->{content}[0]{text}, qr/\AThat is more than 30 calls a minute for pages and tasks\. /, 'with the same sentence';
    is_deeply $rows->(), [ $before->[0], $before->[1] + 1 ], 'and only the other tool was metered';
    ok !$list->('staff')->{isError}, 'another person has theirs' for 1 .. 29;
    ok !$read->('staff')->{result}{isError}, 'and reads as the thirtieth';
    ok $read->('staff')->{result}{isError}, 'and no more';
};

subtest 'who the person is now decides, at each call' => sub {
    # An admin who becomes a member of the staff has the pages of the staff.
    my $person = Registry::DAO::User->find( $db, { id => $members->{admin}->id } );
    $members->{finance_staff}->change_role( $db, 'admin', $person );    # a tenant keeps one admin
    given( admin => 'read_page', { page => 'offer-publishing' } );
    ok told('admin')->{'offer-publishing'}, 'an admin is told of Payments';
    $person->change_role( $db, 'staff', $members->{finance_staff} );
    like refusal( admin => 'read_page', { page => 'offer-publishing' } ), qr/\AThere is no page "offer-publishing" that you can open here\./, 'a member of the staff may not read it';
    ok !told('admin')->{'offer-publishing'}, 'and is not told of it';

    # A parent has no connection. The app is told to connect again, and the consent page says who may.
    $person->change_role( $db, 'parent', $members->{finance_staff} );
    is call( admin => 'read_page', { page => 'admin-dashboard' } )->{error}, 'Unauthorized', 'a parent is refused';
    is $m->tx->res->code, 401, 'with a challenge';
    $person->change_role( $db, 'admin', $members->{finance_staff} );
    given( admin => 'read_page', { page => 'offer-publishing' } );

    # Nor has anybody one with a tenant that is gone, whose address the platform answers.
    my $gone = connector_tenant( $dao, 'leaving' );
    $WHO{leaver} = { host => 'leaving.localhost', token => connect_as( $gone->{admin}, 'leaving.localhost' )->{access_token} };
    given( leaver => 'list_workflows' );
    $dao->db->query( q{UPDATE registry.tenants SET slug = 'left_us' WHERE slug = 'leaving'} );
    is call( leaver => 'read_page', { page => 'tenant-storefront' } )->{error}, 'Unauthorized', 'a token of a tenant that is gone is refused';
    is $m->tx->res->code, 401, 'as any that is not known';
};

done_testing;
