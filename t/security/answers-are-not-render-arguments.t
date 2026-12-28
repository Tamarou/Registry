#!/usr/bin/env perl
# ABOUTME: What a visitor posts to a workflow is shown by its pages, and never says what is rendered or how.
# ABOUTME: Mojolicious runs a render argument named inline as Perl, so an answer of that name must not be one.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use experimental qw(signatures);
use lib qw(lib t/lib);

use Mojolicious::Routes::Route;
use Test::More;
use Test::Registry::DB;
use Test::Registry::Helpers qw( import_all_workflows );
use Test::Registry::Mojo;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::WorkflowRun;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $PERL = 'RAN<%= 7 * 191 %>';
my %HTMX = ( 'HX-Request' => 'true' );

my %PROFILE = ( name => 'A', subdomain => 'an-address', billing_email => 'a@example.test' );

# A client nobody is signed in to, which answers signup's profile step with %$answers: the client and the step's address.
sub signup_with ($answers) {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    $t->get_ok('/tenant-signup')->status_is(200);
    $t->post_ok( '/tenant-signup' => form => {} )->status_is(302);
    my $profile = $t->tx->res->headers->location;
    $t->get_ok($profile)->status_is(200);
    $t->post_ok( $profile => form => { %PROFILE, %$answers } )->status_is(302);
    return ( $t, $profile );
}

sub run_of ($address) {
    my ($id) = $address =~ m{/([0-9a-f-]{36})/};
    return Registry::DAO::WorkflowRun->find( $dao->db, { id => $id } );
}

# The page without what differs between two visits.
sub page_of ($t) {
    my $dom = $t->tx->res->dom;
    return join '|', $t->tx->res->code, $dom->at('h1') ? $dom->at('h1')->all_text : 'no h1',
        $dom->find('form')->map( sub { ( $_->{action} // '' ) =~ s/[0-9a-f-]{36}/RUN/r } )->each, $dom->find('[name]')->map( attr => 'name' )->each;
}

my @RESERVED = grep { Mojolicious::Routes::Route->new->is_reserved($_) } qw(
    action app cb controller data extends format handler inline json layout namespace path status template text variant );
is @RESERVED, 17, 'every name that Mojolicious keeps for itself' or diag "@RESERVED";

my @OURS = qw( run step workflow errors errors_json data_json workflow_progress outcome_definition_id
    _section _not_found resume_run_ids current_user title_html refused self c _S _H mojo.string mojo.maybe mojo.content mojo.rendered mojo.captures registry.brand );

my $as_it_is = do {
    my ( $t, $profile ) = signup_with( {} );
    $t->get_ok($profile)->status_is(200);
    page_of($t);
};

subtest 'no name of an answer changes the page' => sub {
    for my $name ( @RESERVED, @OURS ) {
        my ( $t, $profile ) = signup_with( { $name => $PERL } );
        $t->get_ok($profile);
        is page_of($t), $as_it_is, "$name: the page is as it is without it";
        $t->content_unlike( qr/RAN1337/, "$name: and no Perl ran" );
    }
};

subtest 'the next page, over HTMX' => sub {
    for my $name (@RESERVED) {
        my $t = Test::Registry::Mojo->new('Registry');
        $t->ua->max_redirects(0);
        $t->get_ok('/tenant-signup')->post_ok( '/tenant-signup' => form => {} )->status_is(302);
        my $profile = $t->tx->res->headers->location;
        $t->get_ok($profile)->post_ok( $profile => \%HTMX => form => { %PROFILE, $name => $PERL } );
        $t->status_is(200)->element_exists( 'input[name=admin_email]', "$name: the next form" )->content_unlike( qr/RAN1337/, "$name: and no Perl ran" );
    }
};

subtest 'an answer stored before is no argument either' => sub {
    my ( $t, $profile ) = signup_with( {} );
    run_of($profile)->update_data( $dao->db, { inline => $PERL, text => 'x', status => 500, _not_found => 1, _section => '../index', resume_run_ids => [ run_of($profile)->id ] } );
    $t->get_ok($profile);
    is page_of($t), $as_it_is, 'the page is as it is without them';
    is_deeply $t->app->minion->jobs( { tasks => ['drive_workflow_run'] } )->total, 0, 'and no run is driven';
};

subtest 'nobody is taken for the person whose id they post' => sub {
    my $admin = Registry::DAO::User->create( $dao->db, { username => 'the_admin', name => 'The Admin', user_type => 'admin', email => 'admin@example.test' } );
    Registry::DAO::Tenant->find( $dao->db, { slug => 'registry' } )->add_user( $dao->db, $admin, 0, 'admin' );
    for my $sent ( { 'current_user[id]' => $admin->id }, { 'current_user[id]' => 'no-uuid' }, { 'current_user[user_type]' => 'admin', 'tenant[slug]' => 'registry', 'request_started[x]' => 1 } ) {
        my ( $t, $profile ) = signup_with($sent);
        $t->get_ok($profile);
        is page_of($t), $as_it_is, "@{[ sort keys %$sent ]}: the page is as it is without it";
        $t->element_exists_not( '[data-menu-entry]', 'with no menu of the admin' );
    }
};

subtest 'what was answered is still shown' => sub {
    my ( $t, $profile ) = signup_with( { name => '<b>Mine</b>' } );
    $t->get_ok($profile)->status_is(200);
    is $t->tx->res->dom->at('input[name=name]')->val, '<b>Mine</b>', 'in its field';
};

done_testing;
