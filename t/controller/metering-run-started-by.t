#!/usr/bin/env perl
# ABOUTME: A run started over HTTP is labelled with who started it: staff, parent or anonymous.
# ABOUTME: The label comes from the signed-in user's role in this tenant, never from the request.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows join_tenant );
use Test::Registry::Metering qw( events_for );

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my %user;
for my $role (qw( admin parent )) {
    $user{$role} = Test::Registry::Fixtures::create_user( $dao,
        { username => "sb_$role", name => "SB $role", email => "$role\@startedby.test", user_type => $role } );
    join_tenant( $dao, $user{$role}, $role );
}

# A public workflow, so each caller reaches it and the label is the only difference.
my $slug = 'tenant-signup';

# The started_by label of the run a client starting $slug as $user made.
sub started_by ( $user = undef ) {
    my $t = Test::Registry::Mojo->new('Registry');
    authenticate_as( $t, $user ) if $user;
    my %seen = map { $_->{id} => 1 } events_for( $db, meter_key => 'workflow_runs' )->@*;
    $t->post_ok("/$slug");
    my @new = grep { !$seen{ $_->{id} } && $_->{labels}{workflow} eq $slug } events_for( $db, meter_key => 'workflow_runs' )->@*;
    return $new[0] && $new[0]{labels}{started_by};
}

subtest 'an admin, a parent and a visitor start runs as staff, parent and anonymous' => sub {
    is started_by( $user{admin} ),  'staff',     'an admin';
    is started_by( $user{parent} ), 'parent',    'a parent';
    is started_by(),                'anonymous', 'a visitor';
};

done_testing;
