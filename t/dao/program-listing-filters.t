#!/usr/bin/env perl
# ABOUTME: Tests for ProgramListing filtering, grouping, and location data.
# ABOUTME: Validates query param filtering and program-type grouping for the storefront catalog.

use 5.42.0;
use warnings;
use utf8;

use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Helpers;
use Test::Registry::Sessions qw(make_session session_offer);

use Registry::DAO qw(Workflow);
use Registry::DAO::ProgramType;
use Registry::DAO::Tenant;
use Registry::DAO::WorkflowSteps::ProgramListing;
use Mojo::Home;
use YAML::XS qw(Load);

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;

# Import workflows
my @files = Mojo::Home->new->child('workflows')->list_tree->grep(qr/\.ya?ml$/)->each;
for my $file (@files) {
    next if Load($file->slurp)->{draft};
    Workflow->from_yaml($dao, $file->slurp);
}

# --- Seed program types ---
$dao->db->insert('program_types', {
    name => 'After-School Program', slug => 'after-school',
    config => '{}',
}) unless $dao->find('Registry::DAO::ProgramType', { slug => 'after-school' });

$dao->db->insert('program_types', {
    name => 'Summer Camp', slug => 'summer-camp',
    config => '{}',
}) unless $dao->find('Registry::DAO::ProgramType', { slug => 'summer-camp' });

# --- Test Data: Two locations, two program types, multiple programs ---

my $loc_lincoln = $dao->create(Location => { time_zone => 'America/New_York',
    name         => 'Lincoln Elementary',
    slug         => 'lincoln-elem-filter',
    address_info => { city => 'Orlando' },
    metadata     => {},
});

my $loc_sunset = $dao->create(Location => { time_zone => 'America/New_York',
    name         => 'Sunset Middle School',
    slug         => 'sunset-middle-filter',
    address_info => { city => 'Orlando' },
    metadata     => {},
});

my $teacher = $dao->create(User => { username => 'filter-teacher', user_type => 'staff' });

# A priced session of three days from $n days away, in $location, for $program.
sub on_sale ( $program, $location, $name, $n, $capacity ) {
    my $session = make_session( $dao->db, name => $name, project_id => $program->id,
        location_id => $location->id, teacher_id => $teacher->id, capacity => $capacity,
        days => [ map { days_from_now( $n + $_ ) } 0 .. 2 ] );
    session_offer( $dao->db, $session, price_cents => 10000 );
    return $session;
}

# After-school program at Lincoln
my $prog_lincoln = $dao->create(Project => { status => 'published',
    name              => 'Art at Lincoln',
    slug              => 'art-lincoln-filter',
    notes             => 'After-school art program at Lincoln Elementary',
    program_type_slug => 'after-school',
    metadata          => {},
});
on_sale( $prog_lincoln, $loc_lincoln, 'Fall 2026', 14, 20 );

# After-school program at Sunset
my $prog_sunset = $dao->create(Project => { status => 'published',
    name              => 'Pottery at Sunset',
    slug              => 'pottery-sunset-filter',
    notes             => 'After-school pottery at Sunset Middle School',
    program_type_slug => 'after-school',
    metadata          => {},
});
on_sale( $prog_sunset, $loc_sunset, 'Fall 2026 Sunset', 14, 15 );

# Summer camp (different program type, at Lincoln)
my $prog_camp = $dao->create(Project => { status => 'published',
    name              => 'Summer Art Camp',
    slug              => 'summer-camp-filter',
    notes             => 'Week-long summer art camp',
    program_type_slug => 'summer-camp',
    metadata          => {},
});
on_sale( $prog_camp, $loc_lincoln, 'Week 1 - June', 30, 16 );

# Create a workflow run for the step
my $wf = $dao->find(Workflow => { slug => 'tenant-storefront' });
my $step = $wf->first_step($dao->db);

my $run = $dao->create(WorkflowRun => {
    workflow_id => $wf->id,
    data        => {},
});

# ============================================================
# Test 1: Unfiltered results include all programs
# ============================================================
subtest 'unfiltered results include all programs' => sub {
    my $data = $step->prepare_template_data($dao->db, $run, {});
    my @programs = @{$data->{programs}};

    ok @programs >= 3, 'At least 3 programs returned';

    my %names = map { $_->{project}->name => 1 } @programs;
    ok $names{'Art at Lincoln'}, 'Lincoln program present';
    ok $names{'Pottery at Sunset'}, 'Sunset program present';
    ok $names{'Summer Art Camp'}, 'Summer camp present';
};

# ============================================================
# Test 2: Location data included in results
# ============================================================
subtest 'location name and id included in session data' => sub {
    my $data = $step->prepare_template_data($dao->db, $run, {});
    my @programs = @{$data->{programs}};

    my ($lincoln_prog) = grep { $_->{project}->name eq 'Art at Lincoln' } @programs;
    ok $lincoln_prog, 'Found Lincoln program';

    my $session = $lincoln_prog->{sessions}[0];
    is $session->{location}, 'Lincoln Elementary', 'the location is named in the session data';
    is $session->{location_id}, $loc_lincoln->id, 'and identified';
};

# ============================================================
# Test 3: Filter by location
# ============================================================
subtest 'filter by location' => sub {
    my $data = $step->prepare_template_data($dao->db, $run, {
        location => $loc_lincoln->id,
    });
    my @programs = @{$data->{programs}};

    my %names = map { $_->{project}->name => 1 } @programs;
    ok $names{'Art at Lincoln'}, 'Lincoln program present';
    ok $names{'Summer Art Camp'}, 'Summer camp at Lincoln present';
    ok !$names{'Pottery at Sunset'}, 'Sunset program filtered out';
};

# ============================================================
# Test 4: Filter by program type
# ============================================================
subtest 'filter by program type' => sub {
    my $data = $step->prepare_template_data($dao->db, $run, {
        program_type => 'after-school',
    });
    my @programs = @{$data->{programs}};

    my %names = map { $_->{project}->name => 1 } @programs;
    ok $names{'Art at Lincoln'}, 'Lincoln after-school present';
    ok $names{'Pottery at Sunset'}, 'Sunset after-school present';
    ok !$names{'Summer Art Camp'}, 'Summer camp filtered out';
};

# ============================================================
# Test 5: Programs grouped by type
# ============================================================
subtest 'programs grouped by type in result' => sub {
    my $data = $step->prepare_template_data($dao->db, $run, {});

    ok exists $data->{grouped_programs}, 'grouped_programs key exists';

    my $grouped = $data->{grouped_programs};
    ok $grouped->{'after-school'}, 'after-school group exists';
    ok $grouped->{'summer-camp'}, 'summer-camp group exists';

    my @afterschool = @{$grouped->{'after-school'}};
    is scalar @afterschool, 2, 'Two after-school programs';
};

# ============================================================
# Test 6: Filter options (available locations and types)
# ============================================================
subtest 'filter options provided for template' => sub {
    my $data = $step->prepare_template_data($dao->db, $run, {});

    ok exists $data->{filter_locations}, 'filter_locations provided';
    ok exists $data->{filter_program_types}, 'filter_program_types provided';

    my @locs = @{$data->{filter_locations}};
    ok @locs >= 2, 'At least 2 locations available';

    my @types = @{$data->{filter_program_types}};
    ok @types >= 2, 'At least 2 program types available';
};

subtest 'the platform storefront listing is titled with its name' => sub {
    my $registry_db = $dao->connect_schema('registry')->db;
    my $platform    = Registry::DAO::Tenant->platform($registry_db);
    ok $platform, 'the registry row exists';

    my $data = $step->prepare_template_data($registry_db, $run, {});
    is $data->{page_title}, $platform->name,
        "page_title is the registry row's name";
};

subtest 'a tenant storefront listing is never titled with the platform name' => sub {
    my $admin = $dao->create(User => {
        username => 'storefront_title_admin', user_type => 'admin',
        email => 'storefront-title@example.com', name => 'Title Admin',
    });
    my $tenant = Registry::DAO::Tenant->provision($dao->db, {
        name => 'Title Studio', slug => 'title_studio', users => [$admin],
    });
    my $platform = Registry::DAO::Tenant->platform($dao->db);

    my $tenant_db = $dao->connect_schema($tenant->slug)->db;
    my $data = $step->prepare_template_data($tenant_db, $run, {});
    is $data->{page_title}, 'Title Studio', "page_title is the tenant's name";
    isnt $data->{page_title}, $platform->name, "page_title is not the platform's name";
};

done_testing;
