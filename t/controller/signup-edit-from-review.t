#!/usr/bin/env perl
# ABOUTME: Signup's review page has Edit links: what is changed there is saved, and the person is back at review.
# ABOUTME: Any other post to a step the run has passed is a replay, which changes nothing.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use experimental qw(signatures);
use lib qw(lib t/lib);

use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( import_all_workflows );
use Registry::DAO::Tenant;
use Registry::DAO::WorkflowRun;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my %PROFILE = ( name => 'First Name', subdomain => 'first-name', billing_email => 'first@edit.test' );
my %ADMIN   = ( admin_name => 'Ada Admin', admin_email => 'ada@edit.test', admin_username => 'ada_edit', admin_user_type => 'admin' );
sub member ( $i, $name ) { ( "team_members[$i][name]" => $name, "team_members[$i][email]" => lc("$name\@edit.test") ) }

# Opens the page at $url, which gives the client its form token, and posts it.
sub answer ( $t, $url, $form = {} ) {
    $t->get_ok($url)->status_is(200);
    return $t->post_ok( $url => form => {%$form} )->status_is(302);
}

# A signup at its review page, with two team members: the client and the address of a step.
sub at_review () {
    my $t = Test::Registry::Mojo->new('Registry');
    answer( $t, '/tenant-signup' );
    my $profile = $t->tx->res->headers->location;
    answer( $t, $profile, \%PROFILE );
    answer( $t, $t->tx->res->headers->location, { %ADMIN, member( 0, 'Bea' ), member( 1, 'Cal' ) } );
    my $to = sub ($step) { $profile =~ s{/profile\z}{/$step}r };
    is $t->tx->res->headers->location, $to->('review'), 'at review';
    return ( $t, $to );
}
sub run_data ($url) {
    my ($id) = $url =~ m{/([0-9a-f-]{36})/};
    return Registry::DAO::WorkflowRun->find( $db, { id => $id } )->data;
}

subtest 'an edited profile is saved, and the tenant is made from it' => sub {
    my ( $t, $to ) = at_review();
    $t->get_ok( $to->('review') )->element_exists( qq{a.edit-btn[href\$="/profile"]}, 'the page links to the profile' );
    $t->post_ok( $to->('profile') => form => { %PROFILE, name => 'Second Name', subdomain => 'second-name' } )
      ->status_is(302)->header_is( Location => $to->('review') );
    $t->get_ok( $to->('review') )->status_is(200)->content_like(qr/Second Name/)->content_unlike(qr/First Name/)
      ->content_like( qr/Ada Admin/, 'what was not edited is kept' );
    my $offer = $t->tx->res->dom->at('input[name="offer_version"][checked]')->attr('value');
    $t->post_ok( $to->('review') => form => { terms_accepted => 1, offer_version => $offer } )->status_is(302);
    my $tenant = Registry::DAO::Tenant->find( $db, { slug => 'second_name' } );
    ok $tenant, 'the tenant has the edited address' or return;
    is $tenant->name, 'Second Name', 'and name';
};

subtest 'a web address that is taken can be changed' => sub {
    my ( $t, $to ) = at_review();
    $t->post_ok( $to->('profile') => form => { %PROFILE, subdomain => 'second-name' } )->status_is(302);
    my $offer  = $t->get_ok( $to->('review') )->tx->res->dom->at('input[name="offer_version"][checked]')->attr('value');
    my %commit = ( terms_accepted => 1, offer_version => $offer );
    $t->post_ok( $to->('review') => form => \%commit )->status_is(302)->header_is( Location => $to->('review') );
    $t->get_ok( $to->('review') )->content_like( qr/already taken/, 'refused' );
    $t->post_ok( $to->('profile') => form => { %PROFILE, subdomain => 'third-name' } )->status_is(302);
    $t->post_ok( $to->('review') => form => \%commit )->status_is(302);
    ok( Registry::DAO::Tenant->find( $db, { slug => 'third_name' } ), 'the new one is accepted' );
};

subtest 'what is wrong with the people is said where they are typed' => sub {
    my ( $t, $to ) = at_review();
    my %wrong = (
        'Give an email address for the administrator.'        => { %ADMIN, admin_email => ' ' },
        'Give an email address for Tim.'                      => { %ADMIN, member( 0, 'Tim' ), 'team_members[0][email]' => ' ' },
        'Choose Staff or Administrator as the role of Tim.'   => { %ADMIN, member( 0, 'Tim' ), 'team_members[0][user_type]' => 'bogus' },
    );
    my $before = run_data( $to->('review') );
    for my $said ( sort keys %wrong ) {
        $t->post_ok( $to->('users') => form => $wrong{$said} )->status_is(200)->text_is( '[role=alert] p', $said );
        $t->element_exists( '[name="team_members[0][name]"][value="Tim"]', 'and what was typed is still there' ) if $said =~ /Tim/;
    }
    is_deeply run_data( $to->('review') ), $before, 'and nothing of it is kept';

    $t = Test::Registry::Mojo->new('Registry');
    answer( $t, '/tenant-signup' );
    answer( $t, $t->tx->res->headers->location, \%PROFILE );
    my $users = $t->tx->res->headers->location;
    $t->post_ok( $users => form => { %ADMIN, admin_email => ' ' } )->status_is(200)
      ->text_is( '[role=alert] p', 'Give an email address for the administrator.', 'the first time too' )
      ->element_exists( '[name=admin_name][value="Ada Admin"]' );
};

subtest 'team members can be changed and removed' => sub {
    my ( $t, $to ) = at_review();
    $t->post_ok( $to->('users') => form => { %ADMIN, team_members => '', member( 1, 'Cal' ) } )
      ->status_is(302)->header_is( Location => $to->('review') );
    $t->get_ok( $to->('review') )->content_like(qr/Cal/)->content_unlike(qr/Bea/);

    # As the page posts it with every row removed.
    $t->get_ok( $to->('users') )->status_is(200);
    my %posted = map { $_->attr('name') => $_->attr('value') // '' }
        $t->tx->res->dom->find('#team-setup-form input[name]')->grep( sub { $_->attr('name') !~ /\[/ } )->each;
    $t->post_ok( $to->('users') => form => \%posted )->status_is(302);
    $t->get_ok( $to->('review') )->content_unlike(qr/Cal/)->content_like(qr/No additional team members added/)
      ->content_like( qr/Ada Admin/, 'the administrator is kept' );
    $t->get_ok( $to->('users') )->status_is( 200, 'the page opens again with nobody on it' )
      ->element_exists_not( '[data-rows] [data-row-item]', 'and no row' );
};

subtest 'an edit cannot write what only the server may' => sub {
    my ( $t, $to ) = at_review();
    $t->post_ok( $to->('profile') => form => { %PROFILE, tenant => 'planted', selected_offer_version => 'planted', payment_attempts => 'planted' } )->status_is(302);
    my $data = run_data( $to->('review') );
    ok !exists $data->{tenant}, 'no tenant';
    isnt $data->{selected_offer_version} // '', 'planted', 'no offer';
    ok !exists $data->{payment_attempts}, 'and not the count of attempts';
};

# Two requests at once, in the order that hurts: each loads the run before the other writes.
sub load ($url) {
    my ($id) = $url =~ m{/([0-9a-f-]{36})/};
    my $run = Registry::DAO::WorkflowRun->find( $db, { id => $id } );
    return ( $run, $run->next_step($db) );
}

subtest 'an edit that arrives once the tenant is made is not saved' => sub {
    my ( $t, $to ) = at_review();
    my ( $run, $review ) = load( $to->('review') );
    $run->update_data( $db, { tenant => 'made meanwhile' } );
    ok !$run->revise( $db, $review, 'profile', { name => 'Too Late' } ), 'no error to show';
    is run_data( $to->('review') )->{name}, 'First Name', 'and nothing changed';

    ( $t, $to ) = at_review();
    ( $run, $review ) = load( $to->('review') );
    $db->update( 'workflow_runs', { latest_step_id => $review->id }, { id => $run->id } );
    $run->revise( $db, $review, 'profile', { name => 'Too Late' } );
    is run_data( $to->('review') )->{name}, 'First Name', 'nor once the run has moved on';
};

subtest 'an address edited after it was checked is checked again before the tenant is made' => sub {
    my ( $t, $to ) = at_review();
    my ( $run, $review ) = load( $to->('review') );
    my $offer = $t->get_ok( $to->('review') )->tx->res->dom->at('input[name="offer_version"][checked]')->attr('value');
    $run->update_data( $db, { subdomain => 'admin', selected_offer_version => $offer } );
    my $result = $review->_provision_tenant( $db, $run );
    like "@{ $result->{errors} // [] }", qr/reserved for the platform/, 'the person is told why';
};

subtest 'a post to any other step behind the run changes nothing' => sub {
    my ( $t, $to ) = at_review();
    $t->post_ok( $to->('landing') => form => { name => 'Replayed' } )->status_is(302)->header_is( Location => $to->('review') );
    is run_data( $to->('review') )->{name}, 'First Name', 'the first page is not one review edits';

    # At the users step nothing offers an edit yet: a second press of the profile's button is a replay.
    $t = Test::Registry::Mojo->new('Registry');
    answer( $t, '/tenant-signup' );
    my $profile = $t->tx->res->headers->location;
    answer( $t, $profile, \%PROFILE );
    my $users = $t->tx->res->headers->location;
    $t->post_ok( $profile => form => { %PROFILE, name => 'Replayed' } )->status_is(302)->header_is( Location => $users );
    is run_data($users)->{name}, 'First Name', 'and is not saved';
};

done_testing;
