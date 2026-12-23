#!/usr/bin/env perl
# ABOUTME: An admin adds a person through the screens, and that person can sign in: the account has a name and an address.
# ABOUTME: The form used to ask for a username and a password nothing checks, and never an address, so no one could use the account.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);

use Email::Sender::Simple;
use Test::More;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows );
use Test::Registry::Mojo;
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::User;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $schema = 'addtenant';
my $HOST   = { Host => "$schema.localhost" };
my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'Add Tenant', slug => $schema, users => [] } );
accept_solo( $db, $tenant );
my $admin = Registry::DAO::User->create( $db,
    { username => 'add_admin', name => 'Ada Admin', user_type => 'admin', email => 'ada@add.test' } );
$tenant->add_user( $db, $admin, 0, 'admin' );
$db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $schema, $admin->id );
my $tdb = $dao->connect_schema($schema)->db;

my $t = Test::Registry::Mojo->new('Registry');
$t->ua->max_redirects(0);
authenticate_as( $t, $admin );

my $outbox = Email::Sender::Simple->default_transport;
sub mail_to ($address) { grep { $_->{envelope}{to}[0] eq $address } $outbox->deliveries }

# Fills in the details page and opens the review page. Returns its URL.
sub review (%form) {
    $t->post_ok( '/user-creation' => $HOST => form => {} )->status_is(302);
    my $url = $t->tx->res->headers->location;
    $t->get_ok( $url => $HOST )->status_is(200);
    $t->post_ok( $url => $HOST => form => \%form )->status_is(302);
    $url = $t->tx->res->headers->location;
    $t->get_ok( $url => $HOST )->status_is(200);
    return $url;
}
sub person ($email) { Registry::DAO::User->find( $tdb, { email => $email } ) }

subtest 'the form asks for what an account needs' => sub {
    $t->post_ok( '/user-creation' => $HOST => form => {} )->status_is(302);
    $t->get_ok( $t->tx->res->headers->location => $HOST )->status_is(200)
      ->element_exists('input[name=name][required]')->element_exists('input[type=email][name=email][required]')
      ->element_exists_not( 'input[type=password]', 'and no password' );
};

subtest 'a person added with an invitation' => sub {
    my $url = review( name => 'Tess Teacher', email => 'tess@add.test', user_type => 'staff' );
    $t->content_unlike( qr/has been created|successfully/i, 'the review page claims nothing yet' );
    ok !person('tess@add.test'), 'and nothing is created';

    $t->post_ok( $url => $HOST => form => { name => 'Tess Teacher', email => 'tess@add.test', send_invitation => 1 } )->status_is(302);
    my $tess = person('tess@add.test');
    ok $tess, 'the button creates the account' or return;
    is $tess->name,      'Tess Teacher', 'with the name given';
    is $tess->user_type, 'staff',        'and the type chosen';
    is $tess->username,  'tess',         'and a username from the address';
    is scalar( mail_to('tess@add.test') ), 1, 'the invitation is sent, once';
    ok !$tess->invite_pending, 'and the account is marked as invited';
};

subtest 'a person added without one can still sign in' => sub {
    my $url = review( name => 'Lee Later', email => 'lee@add.test', user_type => 'staff' );
    $t->post_ok( $url => $HOST => form => { name => 'Lee Later', email => 'lee@add.test' } )->status_is(302);
    my $lee = person('lee@add.test');
    ok $lee && $lee->invite_pending, 'the people page shows them as not invited yet';
    is scalar( mail_to('lee@add.test') ), 0, 'and nothing was sent';

    my $visitor = Test::Registry::Mojo->new('Registry');
    $visitor->ua->max_redirects(0);
    $visitor->post_ok( '/auth/magic/request' => $HOST => form => { email => 'lee@add.test' } );
    is scalar( mail_to('lee@add.test') ), 1, 'asking for a sign-in link sends one';
};

subtest 'an address someone here has is refused, and can be changed' => sub {
    my $url = review( name => 'Tess Two', email => 'TESS@add.test', user_type => 'staff' );
    $t->post_ok( $url => $HOST => form => { name => 'Tess Two', email => 'TESS@add.test' } )->status_is(302);
    $t->get_ok( $url => $HOST )->text_like( 'main .alert-error[role=alert] li', qr/already has the address/, 'says why' );
    $t->post_ok( $url => $HOST => form => { name => 'Tess Two', email => 'tess2@add.test' } )->status_is(302);
    ok person('tess2@add.test'), 'another address, given on the same page, is accepted';
};

subtest 'the review page cannot change the account type' => sub {
    my $url = review( name => 'Pat Parent', email => 'pat@add.test', user_type => 'parent' );
    $t->post_ok( $url => $HOST => form => { name => 'Pat Parent', email => 'pat@add.test', user_type => 'admin' } )->status_is(302);
    is person('pat@add.test')->user_type, 'parent', 'it is the one chosen on the details page';
};

done_testing;
