#!/usr/bin/env perl
# ABOUTME: The street of a location, which may be somebody's home, reaches the connector only in the form of that location.
# ABOUTME: Each page is taken twice from one run, as the browser of an admin gets it and as it is written for the connector.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Mojo;
use Test::Registry::Connector qw( connector_tenant connected_client mcp );
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as days_from_now import_all_workflows );
use Test::Registry::Mojo;
use Test::Registry::SoloVersion qw( accept_solo );
use Registry;
use Registry::DAO::Project;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::MCP;
use Registry::MCP::PageText;
use Registry::MCP::Stops;
use Registry::WorkflowScreen;

local $ENV{REGISTRY_BASE_DOMAINS}        = 'localhost';
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;

import_all_workflows($dao);
my $members = connector_tenant( $dao, 'sacp' );
import_all_workflows( $dao->connect_schema('sacp'), rights => 0 );
accept_solo( $dao, $members->{tenant} );
my $db   = $dao->connect_schema('sacp')->db;
my %HOST = ( Host => 'sacp.localhost' );

# Two places. No token is like any word of their streets, units and postal codes.
my %ADDRESS = (
    Annex => { street_address => '17 Marrowbone Lane', unit => '9Q', city => 'Tampa', state => 'FL', postal_code => 'QX9 7ZW' },
    Barn  => { street_address => '4 Thimbleweed Row',  unit => '7Z', city => 'Ocala', state => 'GA', postal_code => 'ZQ4 8XY' },
);
my %SECRET  = ( Annex => qr/Marrowbone|9Q|QX9/, Barn => qr/Thimbleweed|7Z\b|ZQ4/ );
my %place   = map { $_ => Test::Registry::Fixtures::create_location( $db, { name => "The $_", slug => lc, address_info => $ADDRESS{$_} } ) } sort keys %ADDRESS;
my $project = Registry::DAO::Project->create( $db, { name => 'Walk Club', status => 'published', metadata => {} } );

# What runs inside the call of the tool "probe", with the controller of the request.
my $does;
Registry::MCP->server->tool( name => 'probe', description => 'for this test', scopes => ['registry:read'],
    code => sub ( $tool, $args ) { $does->( $tool->context->controller ); return $tool->text_result('done') } );
my $m     = Test::Mojo->new( Test::Registry::Mojo->new('Registry')->app );
my $token = connected_client( Test::Registry::Mojo->new('Registry'), $HOST{Host}, $members->{admin} )->{access_token};

# The page of a step in this run, written for the connector, or undef when the step is closed to it.
sub for_connector ( $slug, $run_id, $step_slug ) {
    my ( $html, $death );
    $does = sub ($c) {
        $html = eval { $c->written( $slug, {}, sub {
            my $on       = $c->dao->db;
            my $workflow = $c->workflow($slug);
            my $step     = $workflow->get_step( $on, { slug => $step_slug } );
            return undef if Registry::MCP::Stops->reason( $on, $workflow, $step );
            return Registry::WorkflowScreen::of_step( $c, $c->runner( remote_address => undef ),
                scalar Registry::DAO::WorkflowRun->find( $on, { id => $run_id } ), $step );
        } ) };
        $death = $@;
    };
    my $answer = mcp( $m, $HOST{Host}, $token, 'tools/call', { name => 'probe', arguments => {} } );
    is $answer->{result}{content}[0]{text}, 'done', "$slug/$step_slug: the call is answered" or diag explain $answer;
    die $death if $death;
    return $html;
}

my $t = Test::Registry::Mojo->new('Registry');
authenticate_as( $t, $members->{admin} );

# Every page of the workflow, as [ step, the browser's HTML, the connector's HTML ], in a run that is answered with these.
sub pages_of ( $slug, @answers ) {
    my @pages;
    $t->get_ok( "/$slug" => \%HOST )->status_is(200);
    while (1) {
        # The first page may have been shown before there is a run.
        my $workflow = Registry::DAO::Workflow->find( $db, { slug => $slug } );
        my ( $run_id, $step ) = $t->tx->req->url->path =~ m{/\Q$slug\E/([^/]+)/([^/]+)\z};
        $step   //= $workflow->first_step($db)->slug;
        $run_id //= $workflow->latest_run($db)->id;
        push @pages, [ $step, $t->tx->res->text, for_connector( $slug, $run_id, $step ) ];
        my $answer = shift @answers or last;
        $t->post_ok( "/$slug/$run_id/$step" => \%HOST => form => $answer )->status_is(302);
        $t->get_ok( $t->tx->res->headers->location => \%HOST )->status_is(200);
    }
    return @pages;
}

my ( $annex, $barn ) = map { $place{$_}->id } qw( Annex Barn );
my %pages = (
    'location-management' => [ pages_of( 'location-management',
        { action => 'edit', id => $annex },
        { name => 'The Annex', time_zone => $place{Annex}->time_zone, $ADDRESS{Annex}->%* },
        { contact_mode => 'existing', contact_id => $members->{staff}->id },
    ) ],
    'program-location-assignment' => [ pages_of( 'program-location-assignment',
        { project_id => $project->id },
        { location_ids => [ $annex, $barn ] },
        { map { ( "location_configs[$_][capacity]" => 5, "location_configs[$_][schedule][monday]" => '15:00' ) } $annex, $barn },
        { 'generation_params[start_date]' => days_from_now(7), 'generation_params[duration_weeks]' => 1, confirm_generation => 1 },
    ) ],
);

subtest 'the street is in the form of its own location and nowhere else' => sub {
    is_deeply { map { my $slug = $_; $slug => [ map { $_->[0] } grep { defined $_->[2] } $pages{$slug}->@* ] } keys %pages }, {
        'location-management'         => [qw( list-or-create location-details complete )],
        'program-location-assignment' => [qw( select-program choose-locations configure-location generate-events complete )],
    }, 'these pages are written for the connector';

    my %html;
    for my $slug ( sort keys %pages ) {
        for my $page ( grep { defined $_->[2] } $pages{$slug}->@* ) {
            my ( $step, $screen, $written ) = @$page;
            $html{$step} = { screen => $screen, written => $written };
            unlike $written, $SECRET{Barn}, "$slug/$step: not the street of the Barn";
            next if $step eq 'location-details';
            unlike $written, $SECRET{Annex}, "$slug/$step: nor that of the Annex";
        }
    }
    like $html{'location-details'}{written}, qr/value="17 Marrowbone Lane"/, 'the form of the Annex has its street';

    for my $step (qw( choose-locations configure-location )) {
        like $html{$step}{screen}, qr/\Q$_\E/, "$step in the browser: $_"
            for '17 Marrowbone Lane, Unit 9Q, Tampa, FL QX9 7ZW', '4 Thimbleweed Row, Unit 7Z, Ocala, GA ZQ4 8XY';
        like $html{$step}{written}, qr/>\Q$_\E</, "$step for the connector: $_" for 'Tampa, FL', 'Ocala, GA';
    }
    for my $step (qw( list-or-create choose-locations configure-location generate-events )) {
        like $html{$step}{written}, qr/\Q$_\E/, "$step has the name $_" for 'The Annex', 'The Barn';
    }
    like $html{'list-or-create'}{written}, qr/Tampa, FL.*Ocala, GA/s, 'and the list the cities';
};

subtest 'no form is withheld for it' => sub {
    my $read = sub ( $slug, $html, $step ) {
        my ($action) = $html =~ m{action="([^"]*/\Q$step\E)"} or return undef;
        return Registry::MCP::PageText->read( $html, { own_path => "/$slug", action => $action } );
    };
    for my $slug ( sort keys %pages ) {
        for my $page ( grep { defined $_->[2] && $_->[0] ne 'complete' } $pages{$slug}->@* ) {
            my $given = $read->( $slug, $page->[2], $page->[0] );
            ok $given && $given->{forms}->@*, "$slug/$page->[0] has a form" or next;
            is_deeply [ grep { $_->{withheld} } $given->{forms}->@* ], [], 'which is not withheld';
        }
    }

    # A run from before city and state were kept.
    my $slug = 'program-location-assignment';
    my $run  = Registry::DAO::Workflow->find( $db, { slug => $slug } )->latest_run($db);
    $run->update_data( $db, { selected_locations => [ map { my %old = %$_; delete @old{qw( city state )}; \%old } $run->data->{selected_locations}->@* ] } );
    is_deeply [ sort keys $run->data->{selected_locations}[0]->%* ], [qw( address capacity id name )], 'a run from before has the address alone';
    my $html  = for_connector( $slug, $run->id, 'configure-location' );
    my $given = $read->( $slug, $html, 'configure-location' );
    like $given->{text}, qr/Annex.*Barn/s, 'its page has the names';
    unlike $html, qr/$SECRET{$_}|$ADDRESS{$_}{city}/, "and nothing of where the $_ is" for sort keys %SECRET;
    is_deeply [ grep { $_->{withheld} } $given->{forms}->@* ], [], 'and its form is not withheld';
};

done_testing;
