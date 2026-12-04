#!/usr/bin/env perl
# ABOUTME: Seeds test data for Jordan's landing page browser tests.
# ABOUTME: Creates registry-like storefront data and loads the custom landing page template.

use 5.42.0;
use warnings;
use utf8;

use lib qw(lib t/lib);
use Registry::DAO qw(Workflow);
use Registry::DAO::Template;
use Registry::DAO::Location;
use Registry::DAO::User;
use Registry::DAO::Project;
use Test::Registry::Sessions qw( make_session );
use Mojo::Home;
use Mojo::File;
use Mojo::JSON qw(encode_json);
use YAML::XS qw(Load);

die "DB_URL not set" unless $ENV{DB_URL};

my $dao = Registry::DAO->new(url => $ENV{DB_URL});

my @files = Mojo::Home->new->child('workflows')->list_tree->grep(qr/\.ya?ml$/)->each;
for my $file (@files) {
    next if Load($file->slurp)->{draft};
    Workflow->from_yaml($dao, $file->slurp);
}

my @tmpl_files = Mojo::Home->new->child('templates')->list_tree->grep(qr/\.html\.ep$/)->each;
for my $file (@tmpl_files) {
    Registry::DAO::Template->import_from_file($dao, $file);
}

# The landing page has its own workflow and its own template now --
# Registry.pm's storefront_workflow sends the registry host to
# registry-storefront/landing, and import_from_file above has already loaded
# it. Overwriting tenant-storefront/program-listing with this content predates
# that split, and it does not stay local to this spec: the template row is
# shared, so every spec that ran afterwards saw the marketing page where the
# program listing should be. Nancy's storefront test was the first to assert
# that listing, and the first to notice.

# All four singletons use find-or-create so re-running is safe.

my $location = Registry::DAO::Location->find($dao->db, { slug => 'online-jordan-test' });
$location //= $dao->create(Location => { time_zone => 'America/New_York',
    name         => 'Online Platform',
    slug         => 'online-jordan-test',
    address_info => { type => 'virtual' },
    metadata     => {},
});

my $teacher = Registry::DAO::User->find($dao->db, { username => 'system-jordan' });
$teacher //= $dao->create(User => {
    username  => 'system-jordan',
    user_type => 'staff',
});

my $project = Registry::DAO::Project->find($dao->db, { slug => 'tae-jordan-test' });
$project //= $dao->create(Project => {
    status   => 'published',
    name     => 'Tiny Art Empire Platform',
    slug     => 'tae-jordan-test',
    notes    => 'Platform for art educators',
    metadata => { registration_workflow => 'tenant-signup' },
});

# One session of the platform program, made only when the program has none yet, to prevent
# accumulation across repeated seed calls. A session is a resource whose days are events; its
# name and resource are numbered from the process id by the helper, so a second browser's seed
# never repeats one.
my $has_session = $dao->db->select('events', 'COUNT(*)', { project_id => $project->id, session_resource_id => { '!=', undef } })->array->[0];
unless ($has_session) {
    make_session($dao->db,
        name        => 'Get Started',
        days        => ['2036-01-01'],
        capacity    => 999999,
        project_id  => $project->id,
        location_id => $location->id,
        teacher_id  => $teacher->id,
    );
}

print encode_json({ status => 'seeded', project_id => $project->id });
