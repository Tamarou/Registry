#!/usr/bin/env perl
# ABOUTME: An email address is the same one in other capitals and with spaces around it, wherever somebody is looked up
# ABOUTME: by it or made with it. Where two accounts differ only in that, nobody is taken for somebody else.
use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::DAO::WorkflowSteps::AccountCheck;

my $tdb  = Test::Registry::DB->new;
my $dao  = $tdb->db;
my $db   = $dao->db;
my $USER = 'Registry::DAO::User';

my sub make ( $username, $email, %more ) {
    return $USER->create( $db, { username => $username, name => "Name $username", email => $email, %more } );
}
my sub found ($email) { my ($user) = $USER->find( $db, { email => $email } ); return $user && $user->username }

# An account as an earlier release could make it: nothing compared its address with the others.
my sub make_as_before ( $username, $email ) {
    my $id = $db->insert( 'users', { username => $username }, { returning => 'id' } )->hash->{id};
    $db->insert( 'user_profiles', { user_id => $id, email => $email, name => $username } );
    return $id;
}
my sub how_many ($email) { return $db->query( 'SELECT count(*) FROM user_profiles WHERE lower(trim(email)) = lower(?)', $email )->array->[0] }

# What $code warned of, and what it gave.
my sub warnings_of ($code) {
    my @warned;
    local $SIG{__WARN__} = sub { push @warned, @_ };
    my $gave = eval { $code->() };
    return ( "@warned", $gave, $@ );
}

subtest 'an account is found in other capitals and with spaces around' => sub {
    make( 'chris', 'Chris@Example.com' );
    is found($_), 'chris', "'$_'" for 'Chris@Example.com', 'chris@example.com', 'CHRIS@EXAMPLE.COM', " chris\@example.com\t\r\n";
    is $USER->find( $db, { email => 'chris@example.com' } )->email, 'Chris@Example.com', 'its address stays as it was typed';
    is found($_), undef, "not '$_'" for 'chris@example.co', 'chri_@example.com', 'ch ris@example.com', '', ' ';
    is scalar( $USER->list( $db, { email => 'CHRIS@example.com' } )->@* ), 1, 'list has the same rule';
    is scalar( $USER->list( $db, { email => [ 'CHRIS@example.com', 'x@example.com' ] } )->@* ), 1, 'also for one of several';
};

subtest 'only the letters A to Z have capitals' => sub {
    make( 'zoe', 'zoé@example.com' );
    is found('ZOé@Example.com'), 'zoe', 'in the letters that do';
    is found('zoÉ@example.com'), undef, 'another letter is another address';
    make( 'zoe2', 'ZOÉ@example.com' );
    is found('zoÉ@example.com'), 'zoe2', 'which can have an account of its own';
    is $db->query( 'SELECT lower(? COLLATE "C")', 'ZOÉ İK@X' )->array->[0], $USER->same_address('ZOÉ İK@X'), 'Perl and the database agree';
};

subtest 'an account made with spaces around the address is found, and none is made so any more' => sub {
    make_as_before( 'spaced', ' Spaced@example.com ' );
    is found('spaced@example.com'), 'spaced';
    is make( 'trimmed', "  Trimmed\@example.com\n" )->email, 'Trimmed@example.com';
};

subtest 'nobody is found by an empty address' => sub {
    make_as_before( 'blank', ' ' );
    is found($_), undef, "not '$_'" for '', ' ';
};

subtest 'two accounts that differ only in capitals' => sub {
    make_as_before( 'two_a', 'two@example.com' );
    make_as_before( 'two_b', 'Two@example.com' );
    is found('two@example.com'), 'two_a', 'each is found by its own address';
    is found(' Two@example.com '), 'two_b';
    my ( $warned, $who ) = warnings_of( sub { found('TWO@example.com') } );
    is $who, undef, 'and neither by a third way to write it';
    like $warned, qr/2 accounts/, 'which is logged';
    unlike $warned, qr/example/i, 'without the address';
};

subtest 'no second account is made for an address in other capitals' => sub {
    make( 'once', 'once@example.com' );
    my ( undef, undef, $error ) = warnings_of( sub { make( 'once_more', ' ONCE@example.com' ) } );
    like $error, qr/already exists/;
    is how_many('once@example.com'), 1;
    ok !$USER->find( $db, { username => 'once_more' } ), 'and nothing of it is left';
};

subtest 'nor are two made at the same time' => sub {
    my $first = Registry::DAO->new( url => $tdb->uri )->db;
    my $tx    = $first->begin;
    $USER->create( $first, { username => 'race_a', name => 'A', email => 'race@example.com' } );
    my $second = Registry::DAO->new( url => $tdb->uri )->db;
    $second->query(q{SET lock_timeout = '500ms'});
    my ( undef, undef, $error ) = warnings_of( sub { $USER->create( $second, { username => 'race_b', name => 'B', email => 'Race@example.com' } ) } );
    like $error, qr/lock timeout/, 'the second waits for the first';
    $tx->commit;
    is how_many('race@example.com'), 1;
};

subtest 'each tenant has its own accounts' => sub {
    Registry::DAO::Tenant->provision( $db, { name => 'Other House', slug => 'otherhouse', users => [] } );
    make( 'here', 'both@example.com' );
    ok make( 'there', 'BOTH@example.com', __tenant_slug => 'otherhouse' ), 'the same address in another tenant';
    my ( undef, undef, $error ) = warnings_of( sub { make( 'there2', 'Both@example.com', __tenant_slug => 'otherhouse' ) } );
    like $error, qr/already exists/, 'but once there';
};

subtest 'account creation in a checkout' => sub {
    make( 'parent_a', 'parent@example.com' );
    my $step = Registry::DAO::WorkflowSteps::AccountCheck->new( id => 1, slug => 'account-check', workflow_id => 1, description => 'x', class => 'x' );
    my %form = ( action => 'create_account', username => 'parent_b', name => 'Parent', email => 'Parent@Example.com' );
    my ( undef, $result ) = warnings_of( sub { $step->process( $db, \%form, {} ) } );
    like $result->{errors}[0], qr/already exists/, 'says of other capitals what it says of the same ones';
    ok $step->validate( $db, { %form, email => '  ' } ), 'and spaces are no address';
};

subtest 'signing up a tenant' => sub {
    $dao->import_workflows( ['workflows/tenant-signup.yml'] );
    my ($workflow) = Registry::DAO::Workflow->find( $db, { slug => 'tenant-signup' } );
    my ($review)   = $workflow->get_step( $db, { slug => 'review' } );
    my ($offer)    = Registry::DAO::WorkflowSteps::TenantPayment::platform_offers_to_tenants($db)->@*;
    my sub sign_up ( $slug, %data ) {
        my $run = Registry::DAO::WorkflowRun->create( $db, { workflow_id => $workflow->id, data => {
            name => $slug, subdomain => $slug, admin_name => 'Owner', selected_offer_version => $offer->{id}, %data } } );
        my $result = $review->process( $db, { terms_accepted => 1 }, $run );
        is $result->{next_step}, 'complete', "$slug is made" or diag explain $result;
        return [ map { $_->{username} } $db->query( q{SELECT username FROM users u JOIN tenant_users tu ON tu.user_id = u.id
            JOIN tenants t ON t.id = tu.tenant_id WHERE t.slug = ? ORDER BY tu.is_primary DESC, username}, $slug )->hashes->@* ];
    }
    make( 'owner', 'owner@example.com', user_type => 'admin' );
    make( 'pat', 'pat@elsewhere.example' );
    is_deeply sign_up( 'firsthouse', admin_email => 'Owner@Example.com', admin_username => 'another_name' ), ['owner'],
        'whoever has the address in other capitals is its admin';
    is how_many('owner@example.com'), 1, 'and gets no second account';
    is_deeply sign_up( 'secondhouse', admin_email => 'fresh@example.com', admin_username => 'fresh',
        team_members => [ { name => 'Fresh', email => ' FRESH@example.com' }, { name => 'Tim', email => 'tim@example.com' } ] ), [ 'fresh', 'tim' ],
        'the admin named again as a team member is there once';
};

done_testing;
