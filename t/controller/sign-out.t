#!/usr/bin/env perl
# ABOUTME: Every signed-in person finds Add a passkey and Sign out in the bar of every page, also when their home has no menu.
# ABOUTME: Sign out is a form with a token: it ends the session, shows the public front page and has the browser drop what it kept.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( import_all_workflows );
use Test::Registry::Mojo;
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO::MagicLinkToken;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;

my $tdb = Test::Registry::DB->new;
my $dao = $tdb->db;
my $db  = $dao->db;
$ENV{DB_URL} = $tdb->uri;
import_all_workflows($dao);

my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'Out House', slug => 'out_house', users => [] } );
accept_solo( $db, $tenant );
my $own  = $dao->connect_schema('out_house');
my $odb  = $own->db;
my $HOST = { Host => 'out_house.localhost' };
my %person;
for my $role (qw( admin staff parent student )) {
    $person{$role} = Registry::DAO::User->create( $db, { username => "out_$role", name => "Out \u$role", user_type => $role, email => "$role\@out.test" } );
    $tenant->add_user( $db, $person{$role}, 0, $role );
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', 'out_house', $person{$role}->id );
}

# A browser that has signed in as people do, by their link.
my sub signed_in ($role) {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    my ( undef, $link ) = Registry::DAO::MagicLinkToken->generate( $odb, { user_id => $person{$role}->id, purpose => 'login' } );
    $t->get_ok( "/auth/magic/$link" => $HOST )->status_is(200);
    $t->post_ok( "/auth/magic/$link/complete" => $HOST )->status_is(302);
    return $t;
}
my sub is_out ($t) { return $t->get_ok( '/auth/register-passkey' => $HOST )->tx->res->code == 302 }

my $OUT = '.shell > form#sign-out[method=post][action="/auth/logout"]';
my sub has_account_ok ( $t, $where ) {
    $t->element_exists( "$OUT input[name=csrf_token]", "$where: a form with the token" )
      ->text_is( '#shell-nav > nav > details.shell-group:last-child > ul button.shell-link[form=sign-out]', 'Sign out', "$where: Sign out, which sends it" )
      ->text_is( '#shell-nav nav > details:last-child > ul > li > a.shell-link[href="/auth/register-passkey"]', 'Add a passkey', "$where: Add a passkey" )
      ->text_is( '#shell-nav nav > details:last-child > summary', 'Account', "$where: in the last group, Account" )
      ->element_exists( 'button.shell-menu-button', "$where: behind Menu on a phone" );
}

subtest 'every person can sign out on every kind of page' => sub {
    my %home = ( admin => '/admin-dashboard', staff => '/admin-dashboard', parent => '/', student => '/' );
    for my $role ( sort keys %person ) {
        my $t = signed_in($role);
        for my $path ( $home{$role}, '/auth/register-passkey', '/terms', '/no/such/page', '/platform-tenants' ) {
            $t->get_ok( $path => $HOST );
            has_account_ok( $t, "$role at $path (" . $t->tx->res->code . ')' );
        }
    }
    my $t = signed_in('parent');
    $t->get_ok( '/session-checkout' => $HOST );
    $t->get_ok( $t->tx->res->headers->location => $HOST ) if $t->tx->res->is_redirect;
    has_account_ok( $t, 'a step of a workflow' );
};

subtest 'a home with no menu still has them' => sub {
    my $home = Registry::DAO::Workflow->home_of( $odb, 'admin-dashboard' );
    Registry::DAO::Workflow->set_home( $odb, 'admin-dashboard', { %$home, menu => [] } );
    my $t = signed_in('admin');
    $t->get_ok( '/admin-dashboard' => $HOST )->status_is(200)->element_exists_not('#shell-nav [data-menu-entry]');
    has_account_ok( $t, 'no menu' );
    Registry::DAO::Workflow->set_home( $odb, 'admin-dashboard', $home );
};

subtest 'the page for a passkey is marked in the menu' => sub {
    my $t = signed_in('staff');
    $t->get_ok( '/auth/register-passkey' => $HOST )->element_exists('#shell-nav a[href="/auth/register-passkey"][aria-current=page]');
    is $t->tx->res->dom->find('[aria-current]')->size, 1, 'alone';
};

subtest 'who is not signed in has neither' => sub {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->get_ok( '/auth/login' => $HOST )->status_is(200)
      ->element_exists_not('form[action="/auth/logout"]')->element_exists_not('button[form=sign-out]')->element_exists_not('.shell-bar a[href="/auth/register-passkey"]');
};

subtest 'signing out ends the session and shows the public front page' => sub {
    my $t = signed_in('admin');
    $t->get_ok( '/admin-dashboard' => $HOST )->status_is(200);
    my $token = $t->tx->res->dom->at("$OUT input[name=csrf_token]")->attr('value');
    $t->post_ok( '/auth/logout' => $HOST => form => { csrf_token => $token } )->status_is(302)->header_is( Location => '/' )
      ->header_is( 'Clear-Site-Data' => '"cache"', 'the browser drops the pages it kept, so Back asks for them again' );
    $t->get_ok( '/' => $HOST )->status_is(200)->element_exists('header.shell-bar a[href="/auth/login"]')->element_exists_not('#shell-nav');
    ok is_out($t), 'and is out';
    $t->get_ok( '/admin-dashboard' => $HOST );
    isnt $t->tx->res->code, 200, 'the dashboard is closed again';
};

subtest 'without the token nobody is signed out' => sub {
    my $t = signed_in('parent');
    $t->post_ok( '/auth/logout' => $HOST => form => { csrf_token => 'wrong' } )->status_is(403);
    ok !is_out($t), 'still in';
    $t->get_ok( '/auth/logout' => $HOST );
    ok !is_out($t), 'nor by opening an address';
};

# A page left open until its session ended still has the button, with a token of that session.
subtest 'who was signed out by time gets the front page, not an error' => sub {
    my $t = Test::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    $t->post_ok( '/auth/logout' => $HOST => form => { csrf_token => 'of a session that ended' } )->status_is(302)->header_is( Location => '/' );
    is_deeply $t->tx->res->cookies, [], 'and no cookie, so a form of another site cannot sign anybody out this way';
};

done_testing;
