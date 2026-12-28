#!/usr/bin/env perl
# ABOUTME: An account is attached to a tenant by its email address only. A username that is taken gives a made one a
# ABOUTME: number, and a typed one a refusal; neither says or changes anything about whoever has it.
use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Registry::DAO;
use Registry::DAO::Location;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::DAO::WorkflowSteps::AccountCheck;
use Registry::DAO::WorkflowSteps::TenantPayment;

my $tdb  = Test::Registry::DB->new;
my $dao  = $tdb->db;
my $db   = $dao->db;
my $USER = 'Registry::DAO::User';

my sub make ( $username, $email, %more ) {
    return $USER->create( $db, { username => $username, name => "Name $username", email => $email, %more } );
}
my sub count_users () { return $db->query('SELECT count(*) FROM users')->array->[0] }

$dao->import_workflows( [ map {"workflows/$_"} qw( tenant-signup.yml location-management.yaml ) ] );
my ($signup) = Registry::DAO::Workflow->find( $db, { slug => 'tenant-signup' } );
my ($review) = $signup->get_step( $db, { slug => 'review' } );
my ($offer)  = Registry::DAO::WorkflowSteps::TenantPayment::platform_offers_to_tenants($db)->@*;

# Presses the button of a signup's review page.
my sub sign_up ( $slug, %data ) {
    my $run = Registry::DAO::WorkflowRun->create( $db, { workflow_id => $signup->id, data => {
        name => $slug, subdomain => $slug, selected_offer_version => $offer->{id}, %data } } );
    return $review->process( $db, {}, $run );
}

# Who belongs to the tenant: [ username, email, role ], the primary admin first.
my sub members ($slug) {
    return $db->query( q{SELECT u.username, p.email, tu.role FROM tenant_users tu JOIN tenants t ON t.id = tu.tenant_id
        JOIN users u ON u.id = tu.user_id JOIN user_profiles p ON p.user_id = u.id
        WHERE t.slug = ? ORDER BY tu.is_primary DESC, u.username}, $slug )->arrays->to_array;
}

my $chris = make( 'chris', 'chris@two.example' );

subtest 'team members get accounts of their own' => sub {
    my $result = sign_up( 'teamhouse', admin_name => 'Ada', admin_email => 'ada@one.example', admin_username => 'ada',
        team_members => [ map { { name => $_->[0], email => $_->[1] } }
            [ 'Chris One', 'chris@one.example' ], [ 'Chris Three', 'Chris@three.example' ], [ 'Ada Too', 'ada@three.example' ] ] );
    is $result->{next_step}, 'complete', 'the tenant is made' or diag explain $result;
    is_deeply members('teamhouse'), [
        [ 'ada', 'ada@one.example', 'admin' ],
        [ 'ada2', 'ada@three.example', 'staff' ],
        [ 'chris2', 'chris@one.example', 'staff' ],
        [ 'chris3', 'Chris@three.example', 'staff' ],
    ], 'each with the address that was given';
    is_deeply $db->query( 'SELECT count(*) FROM tenant_users WHERE user_id = ?', $chris->id )->array, [0], 'who had the username belongs to no tenant';
};

subtest 'a typed username that is taken is refused' => sub {
    my $before = count_users();
    for my $data (
        { admin_name => 'New', admin_email => 'new@one.example', admin_username => 'chris' },
        { admin_name => 'New', admin_email => 'new@one.example', admin_username => ' chris ' },
        { admin_name => 'New', admin_username => 'chris' },
        { users => [ { name => 'New', email => 'new@one.example', username => 'chris' } ] },
    ) {
        my $result = sign_up( 'typedhouse', %$data );
        is $result->{next_step}, $review->id, 'the review page stays';
        is_deeply $result->{errors}, [q{The username 'chris' is taken. Please choose another one.}], 'and says so';
        ok !Registry::DAO::Tenant->find( $db, { slug => 'typedhouse' } ), 'no tenant is made';
        is count_users(), $before, 'and no account';
    }
    my $result = sign_up( 'typedhouse', admin_name => 'New', admin_email => 'new@one.example', admin_username => 'new_one' );
    is $result->{next_step}, 'complete', 'another one is accepted' or diag explain $result;
    is_deeply members('typedhouse'), [ [ 'new_one', 'new@one.example', 'admin' ] ];
};

subtest 'whoever has the address is attached, whatever username was typed' => sub {
    is sign_up( 'chrishouse', admin_name => 'Chris', admin_email => 'CHRIS@two.example', admin_username => 'ada' )->{next_step}, 'complete';
    is_deeply [ map { $_->[0] } members('chrishouse')->@* ], ['chris'];
};

subtest 'the role is the one chosen at signup, not that of the account elsewhere' => sub {
    my %old = map { $_ => make( "old_$_", "$_\@old.example", user_type => $_ ) } qw( parent student staff admin );
    for my $was (qw( parent student staff admin )) {
        my $result = sign_up( "$was\_led", admin_name => 'Old', admin_email => "$was\@old.example", admin_username => 'x', admin_user_type => 'staff',
            team_members => [ { name => 'Old', email => "$was\@old.example", user_type => 'staff' }, { name => 'Chris', email => 'chris@two.example', user_type => 'admin' },
                $was eq 'admin' ? () : { name => 'Boss', email => 'admin@old.example', user_type => 'staff' } ] );
        is $result->{next_step}, 'complete', "led by who was a $was" or diag explain $result;
        my %role = map { $_->[0] => $_->[2] } members("$was\_led")->@*;
        my %want = ( old_admin => 'staff', "old_$was" => 'admin', chris => 'admin' );
        is_deeply \%role, \%want, 'each has the role of the form';
        is_deeply { $db->query("SELECT username, user_type FROM $was\_led.users")->arrays->map( sub { @$_ } )->@* }, \%want, 'and the same one in the schema of the tenant';
    }
    is $USER->find( $db, { id => $old{$_}->id } )->user_type, $_, "the $_ account itself is as it was" for keys %old;
};

subtest 'every new tenant has an admin' => sub {
    is sign_up( 'listhouse', users => [ { name => 'Lee', email => 'lee@one.example', username => 'lee', user_type => 'staff' } ] )->{next_step}, 'complete';
    my $parent = make( 'solo_parent', 'solo@one.example', user_type => 'parent' );
    Registry::DAO::Tenant->provision( $db, { name => 'Direct', slug => 'directhouse', users => [$parent] } );
    is members($_)->[0][2], 'admin', $_ for qw( listhouse directhouse );
};

subtest 'no username typed' => sub {
    for my $n ( 1, 2 ) {
        is sign_up( "blank$n", admin_name => 'Bo', admin_email => "bo\@$n.example", admin_username => ' ' )->{next_step}, 'complete';
    }
    is_deeply [ map { members($_)->[0][0] } qw( blank1 blank2 ) ], [ 'bo', 'bo2' ], 'one is made from the address';
};

subtest 'an account made in a checkout' => sub {
    my $step = Registry::DAO::WorkflowSteps::AccountCheck->new( id => 1, slug => 'account', workflow_id => 1, description => 'x', class => 'x' );
    my $before = count_users();
    my @warned;
    local $SIG{__WARN__} = sub { push @warned, @_ };
    my $result = $step->process( $db, { action => 'create_account', username => 'chris', name => 'Pat', email => 'pat@one.example' }, {} );
    is_deeply $result, { errors => [q{The username 'chris' is taken. Please choose another one.}] };
    is count_users(), $before, 'no account is made';
    is_deeply \@warned, [], 'and nothing is logged';
};

subtest 'the contact person of a location' => sub {
    my ($workflow) = Registry::DAO::Workflow->find( $db, { slug => 'location-management' } );
    my ($step)     = $workflow->get_step( $db, { slug => 'select-contact' } );
    my %contact;
    for my $email ( 'a.b@place.example', 'a-b@place.example', 'chris@place.example' ) {
        my $run = Registry::DAO::WorkflowRun->create( $db, { workflow_id => $workflow->id,
            data => { location_pending => { name => "Place $email", address_info => {}, time_zone => 'America/New_York' } } } );
        my $result = $step->process( $db, { contact_mode => 'new', contact_name => 'New', contact_email => $email }, $run );
        is $result->{next_step}, 'complete', "$email is accepted" or diag explain $result;
        my $location = Registry::DAO::Location->find( $db, { name => "Place $email" } ) or next;
        is $USER->find( $db, { id => $location->contact_person_id } )->email, $email, 'and is the contact';
    }
};

subtest 'the first admin of the platform' => sub {
    make( 'boss@platform.example', 'someone@else.example' );
    $db->query( q{DELETE FROM tenant_users WHERE tenant_id = (SELECT id FROM tenants WHERE slug = 'registry')} );
    my $platform = Registry::DAO::Tenant->bootstrap_platform( $db,
        { PLATFORM_STRIPE_ACCOUNT_ID => 'acct_test1', PLATFORM_STRIPE_READY => 'false', PLATFORM_ADMIN_EMAIL => 'boss@platform.example' } );
    is_deeply members('registry'), [ [ 'boss', 'boss@platform.example', 'admin' ] ], 'has a username nobody had';
};

subtest 'an account made in the schema of another tenant' => sub {
    make( 'dee', 'dee@one.example' );
    is $USER->username_for_email( $db, 'dee@x.example', schema => 'teamhouse' ), 'dee', 'is compared with the accounts there';
    is $USER->username_for_email( $db, 'chris@x.example', schema => 'teamhouse' ), 'chris', 'and only with those';
    is $USER->username_for_email( $db, 'ada@x.example', schema => 'teamhouse' ), 'ada3';
};

done_testing;
