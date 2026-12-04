#!/usr/bin/env perl
# ABOUTME: Nancy user journey: program discovery -- browse programs and the sessions on sale on the storefront
# ABOUTME: Tests the public tenant storefront workflow and session availability without authentication

use 5.42.0;
use warnings;
use utf8;

use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers;
use Test::Registry::Sessions qw(make_session session_offer);

use Registry::DAO qw(Workflow);
use Registry::DAO::User;
use Registry::DAO::Location;
use Registry::DAO::Project;
use Mojo::Home;
use YAML::XS qw(Load);

my $tdb = Test::Registry::DB->new;
my $db  = $tdb->db;
$ENV{DB_URL} = $tdb->uri;

# Seeded DB templates (from registry-landing-page-template) override the
# default filesystem storefront with a marketing landing page that doesn't
# list programs. Nancy is testing the program listing view, so remove the
# override here and let the default template render the seeded fixtures.
$db->db->query(
    q{DELETE FROM templates WHERE name = 'tenant-storefront/program-listing'}
);

# Import workflows
my @files = Mojo::Home->new->child('workflows')->list_tree->grep(qr/\.ya?ml$/)->each;
for my $file (@files) {
    next if Load($file->slurp)->{draft};
    Workflow->from_yaml($db, $file->slurp);
}

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper( dao => sub { $db } );

# Create a location (school) Nancy will browse
my $school = Test::Registry::Fixtures::create_location( $db, {
    name  => 'Riverside Elementary',
    slug  => 'riverside-elementary',
    notes => 'Home of the River Otters',
} );

# Create programs at this school
my $art_program = Test::Registry::Fixtures::create_project( $db, {
    name  => 'After School Arts',
    notes => 'Creative arts for grades 1-5',
} );

my $stem_program = Test::Registry::Fixtures::create_project( $db, {
    name  => 'STEM Explorers',
    notes => 'Science and technology after school',
} );

# Create a teacher user so events have an assigned teacher
my $teacher = Test::Registry::Fixtures::create_user( $db, {
    username  => 'nancy_disc_teacher',
    name      => 'Ms Rivera',
    email     => 'ms.rivera@riverside.edu',
    user_type => 'staff',
} );

# The storefront lists a session only while it is still to start, so its days
# have to be derived from the run date rather than written down.
my @term = map { days_from_now($_) } 14, 15, 16;

my $art_session = make_session( $db,
    name => 'Fall 2026 Arts', project_id => $art_program->id, location_id => $school->id,
    teacher_id => $teacher->id, capacity => 20, days => [@term], start => '15:00', minutes => 90,
);
my $stem_session = make_session( $db,
    name => 'Fall 2026 STEM', project_id => $stem_program->id, location_id => $school->id,
    teacher_id => $teacher->id, capacity => 15, days => [@term], start => '16:00', minutes => 90,
);
session_offer( $db, $art_session,  price_cents => 12000 );
session_offer( $db, $stem_session, price_cents => 15000 );

subtest 'Storefront is accessible without authentication' => sub {
    $t->get_ok('/')
      ->status_is(200, 'Storefront returns 200');
};

subtest 'Storefront shows available programs' => sub {
    $t->get_ok('/tenant-storefront')
      ->status_is(200)
      ->content_like( qr/After School Arts/i, 'Art program listed' )
      ->content_like( qr/STEM Explorers/i,    'STEM program listed' );
};

subtest 'Storefront shows each session with its price and free seats' => sub {
    $t->get_ok('/tenant-storefront')
      ->status_is(200)
      ->content_like( qr/Fall 2026 Arts/,  'Art session listed' )
      ->content_like( qr/From \$120/,       'at the price anyone can get' )
      ->content_like( qr/20 spots left/,   'with its free seats' )
      ->content_like( qr/Fall 2026 STEM/,  'STEM session listed' )
      ->content_like( qr/From \$150/,       'at its price' );
    ok $t->tx->res->dom->at('a[href="/session-checkout"]'), 'and a way into checkout';
};

subtest 'Sessions have days at the school location' => sub {
    for my $session ( $art_session, $stem_session ) {
        my $days = $session->session_days($db);
        is( scalar(@$days), 3, 'the session has its three days' );
    }
    is( $db->select( 'events', 'count(*)', { session_resource_id => $art_session->id, location_id => $school->id } )->array->[0],
        3, 'all at the school' );
};

done_testing;
