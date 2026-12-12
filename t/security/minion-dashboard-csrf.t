#!/usr/bin/env perl
# ABOUTME: An operator can retry and remove jobs from Minion's dashboard, which sends a PATCH carrying the session's CSRF token.
# ABOUTME: A tokenless PATCH is refused: cross-site or origin-less by Registry, and same-origin by Minion's own check.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Mojo;
use Mojo::DOM;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as );
use Registry::DAO::Tenant;

my $test_db = Test::Registry::DB->new;
my $db      = $test_db->db->db;
$ENV{DB_URL} = $test_db->uri;

my $alex = Registry::DAO::Tenant->platform($db)->primary_user($db);

# Plain Test::Mojo on purpose: Test::Registry::Mojo adds a CSRF token to every
# form post, and the point here is choosing, request by request, whether one
# goes along.
my $t = Test::Mojo->new('Registry');
$t->ua->max_redirects(0);
authenticate_as( $t, $alex );
my $minion = $t->app->minion;
my $own    = $t->ua->server->url->path('')->to_string =~ s{/\z}{}r;

# What the dashboard's script sends: a PATCH to its API, with the token its page
# was rendered with in the body. Leave the token out to send what a forger would.
sub dashboard_patch ( $id, $do, $token, %headers ) {
    my %form = ( id => $id, do => $do );
    $form{csrf_token} = $token if defined $token;
    $t->patch_ok( '/platform/jobs/api/jobs' => \%headers => form => \%form );
}

my $token = Mojo::DOM->new( $t->ua->get('/')->res->body )->at('meta[name="csrf-token"]')->attr('content');

sub a_job { $minion->enqueue( 'csrf_probe', [], { queue => 'csrf_probe' } ) }

subtest 'an operator can remove a job from the dashboard' => sub {
    my $id = a_job();
    dashboard_patch( $id, 'remove', $token, Origin => $own )->status_is( 200, 'the dashboard handles it' );
    ok !$minion->job($id), 'and the job is gone';
};

subtest 'an operator can retry a job from the dashboard' => sub {
    my $id = a_job();
    dashboard_patch( $id, 'retry', $token, Referer => "$own/platform/jobs" )->status_is( 200, 'a same-origin Referer will do' );
    is $minion->job($id)->info->{retries}, 1, 'and the job was retried';
};

subtest 'a cross-site PATCH without a token is refused' => sub {
    my $id = a_job();
    dashboard_patch( $id, 'remove', undef, Origin => 'https://evil.example' )->status_is(403);
    ok $minion->job($id), 'the job is still there';
};

subtest 'a PATCH without a token, origin, or referer is refused' => sub {
    my $id = a_job();
    dashboard_patch( $id, 'remove', undef )->status_is(403);
    ok $minion->job($id), 'the job is still there';
};

subtest 'a same-origin PATCH without a token is refused by Minion' => sub {
    my $id = a_job();
    dashboard_patch( $id, 'remove', undef, Origin => $own )->status_is(400);
    ok $minion->job($id), 'the job is still there';
};

done_testing;
