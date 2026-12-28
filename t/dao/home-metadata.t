#!/usr/bin/env perl
# ABOUTME: Workflow->validate_home judges a home's roles, rank and menu; set_home validates through it, then writes them to the first step's metadata.
# ABOUTME: A refused home writes nothing, other metadata keys survive, and one tenant's home never touches another's rows.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);

use Test::More;
use Test::Exception;
use Test::Registry::DB;
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::Workflow;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;

Registry::DAO::Tenant->provision( $dao->db, { name => 'Home Alpha', slug => 'home_alpha', users => [] } );
Registry::DAO::Tenant->provision( $dao->db, { name => 'Home Beta',  slug => 'home_beta',  users => [] } );
my $adb = $dao->connect_schema('home_alpha')->db;
my $bdb = $dao->connect_schema('home_beta')->db;

# A two-step workflow in the schema $on is on, whose first step carries $metadata.
sub workflow_with ( $on, $slug, $metadata = {} ) {
    my $wf = Registry::DAO::Workflow->create( $on, { slug => $slug, name => $slug, description => 'x', roles => ['admin'] } );
    $wf->add_step( $on, { slug => 'landing', description => 'x', class => 'Registry::DAO::WorkflowStep', metadata => $metadata } );
    $wf->add_step( $on, { slug => 'next',    description => 'x', class => 'Registry::DAO::WorkflowStep', metadata => { untouched => 1 } } );
    return $wf;
}

# Every step's metadata in the schema $on is on, by workflow and step slug.
sub all_metadata ($on) {
    return $on->query( q{
        SELECT w.slug || '/' || s.slug AS k, s.metadata
          FROM workflows w JOIN workflow_steps s ON s.workflow_id = w.id
         ORDER BY 1
    } )->expand->hashes->reduce( sub { $a->{ $b->{k} } = $b->{metadata}; $a }, {} );
}

sub first_metadata ( $on, $slug ) {
    return Registry::DAO::Workflow->find( $on, { slug => $slug } )->first_step($on)->metadata;
}

for my $on ( $adb, $bdb ) {
    workflow_with( $on, 'tenant-home', { background => 'kept' } );
    workflow_with( $on, $_ ) for qw( people schedule );
}

my $valid = {
    home_for  => [ 'admin', 'staff' ],
    home_rank => 5,
    menu      => [
        { slug => 'people',   label => 'People' },
        { slug => 'schedule', label => 'Schedule', group => 'Classes' },
    ],
};

# Refuses $home on tenant-home in $adb with $why, writing nothing anywhere.
sub refused ( $home, $why, $name ) {
    my %before = ( a => all_metadata($adb), b => all_metadata($bdb) );
    throws_ok { Registry::DAO::Workflow->set_home( $adb, 'tenant-home', $home ) } $why, $name;
    is_deeply { a => all_metadata($adb), b => all_metadata($bdb) }, \%before, "  and wrote nothing";
}

sub with ( $key, $value ) { return { %$valid, $key => $value } }
sub with_entry ($entry)   { return with( menu => [ $valid->{menu}[0], $entry ] ) }

subtest 'a valid menu is written to the first step' => sub {
    my $stored = Registry::DAO::Workflow->set_home( $adb, 'tenant-home', $valid );
    is_deeply first_metadata( $adb, 'tenant-home' ), { %$valid, background => 'kept' }, 'the first step carries the home';
    is_deeply $stored, first_metadata( $adb, 'tenant-home' ), 'and set_home returns what it stored';
    is_deeply [ map { $_->slug } Registry::DAO::Workflow->homes_for_role( $adb, 'staff' ) ], ['tenant-home'],
        'the home resolves for the roles it names';
    is_deeply Registry::DAO::Workflow->home_of( $adb, 'tenant-home' ), $valid, 'home_of reads back exactly the home';
    is_deeply all_metadata($adb)->{'tenant-home/next'}, { untouched => 1 }, 'the second step is untouched';
};

subtest 'set_home keeps other keys' => sub {
    Registry::DAO::Workflow->set_home( $adb, 'tenant-home', { home_for => ['admin'] } );
    is_deeply first_metadata( $adb, 'tenant-home' ), { home_for => ['admin'], background => 'kept' },
        'background survives, and home keys the new home omits are gone';
    Registry::DAO::Workflow->set_home( $adb, 'tenant-home', $valid );
    is first_metadata( $adb, 'tenant-home' )->{background}, 'kept', 'and survives a second write';
};

subtest 'unknown roles are refused' => sub {
    refused( with( home_for => [ 'admin', 'operator' ] ), qr/unknown role operator/, 'a role the application lacks' );
    refused( with( home_for => ['Admin'] ),                qr/unknown role Admin/,    'a case variant' );
};

subtest 'rank and roles are typed' => sub {
    refused( with( home_rank => 1.5 ),     qr/home_rank must be an integer/, 'a fractional rank' );
    refused( with( home_rank => '5' ),     qr/home_rank must be an integer/, 'a rank written as text' );
    refused( with( home_rank => 'first' ), qr/home_rank must be an integer/, 'a word for a rank' );
    refused( with( home_rank => [5] ),     qr/home_rank must be an integer/, 'a list for a rank' );
    refused( with( home_for => 'admin' ),          qr/home_for must be a list/, 'home_for as a string' );
    refused( with( home_for => { admin => 1 } ),   qr/home_for must be a list/, 'home_for as a mapping' );
    refused( { %$valid, home_for => undef },       qr/home_for must be a list/, 'home_for as null' );
    refused( { home_rank => 1, menu => [] },       qr/home_for must be a list/, 'home_for missing' );
    refused( with( home_for => [ ['admin'] ] ),    qr/unknown role/,           'a role that is not text' );
};

subtest 'menu names only slugs' => sub {
    for my $target ( 'https://evil.example', '//evil.example', '/admin/people', 'javascript:alert(1)', 'peo ple', 'People', '' ) {
        refused( with_entry( { slug => $target, label => 'Evil' } ), qr/not a workflow slug/, "refuses '$target'" );
    }
    refused( with_entry( { slug => 'no-such-workflow', label => 'Gone' } ), qr/names no workflow here: no-such-workflow/,
        'a slug the schema lacks' );
    refused( with_entry( { label => 'Nameless' } ), qr/not a workflow slug/, 'an entry with no slug' );
    refused( with_entry( { slug => ['people'], label => 'List' } ), qr/not a workflow slug/, 'a slug that is not text' );
};

subtest 'labels are text' => sub {
    refused( with_entry( { slug => 'schedule', label => 42 } ),            qr/label must be text/, 'a number' );
    refused( with_entry( { slug => 'schedule', label => ['Schedule'] } ),  qr/label must be text/, 'a list' );
    refused( with_entry( { slug => 'schedule', label => { en => 'S' } } ), qr/label must be text/, 'a mapping' );
    refused( with_entry( { slug => 'schedule' } ),                         qr/label must be text/, 'a missing label' );
    refused( with_entry( { slug => 'schedule', label => '   ' } ),         qr/label must be text/, 'a blank label' );
    refused( with_entry( { slug => 'schedule', label => 'S', group => 7 } ), qr/group must be text/, 'a group that is not text' );
};

subtest 'menu entries take no extra keys' => sub {
    for my $key (qw( href class onclick roles )) {
        refused( with_entry( { slug => 'schedule', label => 'Schedule', $key => 'x' } ), qr/menu entry takes no key: $key/,
            "refuses $key" );
    }
    refused( with( menu => 'people' ),             qr/menu must be a list/,          'a menu that is not a list' );
    refused( with( menu => [ 'people' ] ),         qr/menu entry must be a mapping/, 'an entry that is not a mapping' );
    refused( { %$valid, background => 'stolen' },  qr/home takes no key: background/, 'a home key set_home does not own' );
    refused( 'not a home',                         qr/home must be a mapping/,        'a home that is not a mapping' );
};

subtest 'refused set_home writes nothing' => sub {
    my $before = first_metadata( $adb, 'tenant-home' );
    my $bad    = with( menu => [ @{ $valid->{menu} }, { slug => 'https://evil.example', label => 'Evil' } ] );
    refused( $bad, qr/not a workflow slug/, 'one bad entry among good ones' );
    is_deeply first_metadata( $adb, 'tenant-home' ), $before, 'the previous home is intact';
};

subtest 'unknown slug writes nothing' => sub {
    my %before = ( a => all_metadata($adb), b => all_metadata($bdb) );
    throws_ok { Registry::DAO::Workflow->set_home( $adb, 'no-such-home', $valid ) } qr/no workflow here: no-such-home/,
        'a workflow the schema lacks';
    is_deeply { a => all_metadata($adb), b => all_metadata($bdb) }, \%before, 'and wrote nothing';
    is +Registry::DAO::Workflow->home_of( $adb, 'no-such-home' ), undef, 'home_of has no home for it';
};

subtest 'validate_home judges a home without writing it' => sub {
    my %before = ( a => all_metadata($adb), b => all_metadata($bdb) );
    lives_ok { Registry::DAO::Workflow->validate_home( $adb, $valid ) } 'a valid home passes';
    throws_ok { Registry::DAO::Workflow->validate_home( $adb, with_entry( { slug => 'people', lable => 'People' } ) ) }
        qr/menu entry takes no key: lable/, 'a typo in a menu entry is refused';
    throws_ok { Registry::DAO::Workflow->validate_home( $bdb, with_entry( { slug => 'no-such-flow', label => 'x' } ) ) }
        qr/names no workflow here: no-such-flow/, 'a slug the schema lacks is refused';
    is_deeply { a => all_metadata($adb), b => all_metadata($bdb) }, \%before, 'and nothing is written';
};

subtest 'one tenant sets its home and no other' => sub {
    my $before_b = all_metadata($bdb);
    my $before_r = all_metadata( $dao->db );
    Registry::DAO::Workflow->set_home( $adb, 'tenant-home', with( home_rank => 0 ) );
    is first_metadata( $adb, 'tenant-home' )->{home_rank}, 0, "tenant A's home changed";
    is_deeply all_metadata($bdb), $before_b, "tenant B's rows, same slugs, are untouched";
    is_deeply all_metadata( $dao->db ), $before_r, "registry's rows are untouched";

    workflow_with( $bdb, 'beta-only' );
    refused( with_entry( { slug => 'beta-only', label => 'Beta' } ), qr/names no workflow here: beta-only/,
        "a menu cannot name another tenant's workflow" );

    throws_ok { Registry::DAO::Workflow->set_home( $dao, 'tenant-home', $valid ) } qr/no workflow here/,
        'a Registry::DAO handle sets homes in its own schema only';
};

done_testing;
