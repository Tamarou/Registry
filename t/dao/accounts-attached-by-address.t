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

# More tenants are made here than a day has places for.
$db->query( q{UPDATE resources SET limits = jsonb_set(limits, '{0,units}', '1000') WHERE name = 'new studio signup'} );

# Presses the button of a signup's review page.
my sub sign_up ( $slug, %data ) {
    my $run = Registry::DAO::WorkflowRun->create( $db, { workflow_id => $signup->id, data => {
        name => $slug, subdomain => $slug, selected_offer_version => $offer->{id}, %data } } );
    return $review->process( $db, { terms_accepted => 1 }, $run );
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

# What the new tenant holds of its people: all of its own rows, by address, but for the id and the time.
my sub copies ($slug) {
    return { map { my $row = $_; delete $row->@{qw( id user_id created_at )}; ( $row->{email} => $row ) }
        $db->query("SELECT * FROM $slug.users u JOIN $slug.user_profiles p ON p.user_id = u.id")->hashes->@* };
}
my sub copy_of ( $name, $email, $username, $role, $pending ) {
    return { name => $name, email => $email, username => $username, user_type => $role, invite_pending => $pending, finances => 0,
        map { $_ => undef } qw( passhash birth_date grade email_verified_at deactivated_at phone data ) };
}

subtest 'a typed username that is taken gets a number' => sub {
    is sign_up( 'typedhouse', admin_name => 'New', admin_email => 'new@one.example', admin_username => ' chris ' )->{next_step}, 'complete';
    like members('typedhouse')->[0][0], qr/\Achris\d+\z/;
    is sign_up( 'freehouse', admin_name => 'New', admin_email => 'free@one.example', admin_username => 'My Name' )->{next_step}, 'complete';
    is members('freehouse')->[0][0], 'My Name', 'a free one is kept as typed';
    my $long = 'x' x 255;
    is sign_up( "long$_", admin_name => 'New', admin_email => "long$_\@one.example", admin_username => $long )->{next_step}, 'complete', 'also the longest' for 1, 2;
};

subtest 'signup answers the same whether an address has an account or not' => sub {
    make( 'known', 'known@old.example', phone => '555-1234', data => '{"private":"note"}', birth_date => '1980-01-01', grade => '5' );
    $db->query( q{UPDATE users SET email_verified_at = now(), finances = true, deactivated_at = now(), passhash = 'x' WHERE username = 'known'} );
    my ( $n, @answers ) = (0);
    for my $email ( 'KNOWN@old.example', 'unknown@old.example' ) {
        my %answer;
        for my $username (qw( known free_one )) {
            my $slug   = 'same' . ++$n;
            my $result = sign_up( $slug, admin_name => 'Typed', admin_email => $email, admin_username => $username );
            $answer{"admin $username"} = { ( map { $_ => $result->{$_} } qw( next_step errors tenant_created ) ), copy => copies($slug)->{$email} };
            is_deeply $answer{"admin $username"}{copy}, copy_of( 'Typed', $email, $username, 'admin', 0 ), 'the tenant holds what was typed';
        }
        my $slug = 'same' . ++$n;
        $answer{member} = [ sign_up( $slug, admin_name => 'Ada', admin_email => 'ada@one.example', admin_username => 'ada',
            team_members => [ { name => 'Typed', email => $email, user_type => 'staff' } ] )->{next_step}, copies($slug)->{$email} ];
        is_deeply $answer{member}[1], copy_of( 'Typed', $email, lc $email =~ s/\@.*//r, 'staff', 1 ), 'a member is not invited yet';
        for my $wrong ( [ user_type => 'bogus' ], [ user_type => 'parent' ], [ name => 'x' x 256 ] ) {
            push $answer{wrong}->@*, sign_up( 'wrong', admin_name => 'Typed', admin_email => $email, admin_username => 'known',
                team_members => [ { name => 'Tim', email => 'tim@old.example', @$wrong } ] );
        }
        push $answer{wrong}->@*, sign_up( 'wrong', admin_name => 'Typed', admin_email => $email, admin_username => 'x' x 256 );
        ok !( grep { !$_->{errors} } $answer{wrong}->@* ), 'what is wrong is refused';
        delete $_->{copy} for grep { ref eq 'HASH' } values %answer;
        pop $answer{member}->@*;
        push @answers, \%answer;
    }
    is_deeply $answers[0], $answers[1];
    is $db->query(q{SELECT phone FROM user_profiles WHERE email = 'known@old.example'})->array->[0], '555-1234', 'the account itself is as it was';
};

subtest 'who is attached can be sent an invitation' => sub {
    my $tenant = Registry::DAO::Tenant->find( $db, { slug => 'same3' } );
    my ($person) = $USER->find( my $there = $tenant->dao($db)->db, { email => 'known@old.example' } );
    ok $person->invite_pending, 'nobody has told them yet';
    ok $tenant->invite_user( $db, $person, 'Ada' ), 'the invitation goes out';
    ok !$USER->find( $there, { id => $person->id } )->invite_pending, 'and now they are told';
};

subtest 'nobody is looked for before what was typed is found right' => sub {
    my $before = count_users();
    for my $email ( '', '  ' ) {
        my $result = sign_up( 'emptyhouse', admin_name => 'Ada', admin_email => $email, admin_username => 'ada' );
        is_deeply $result->{errors}, ['Missing required information: Contact email, Admin email'], "'$email' is no address";
        $result = sign_up( 'emptyhouse', admin_name => 'Ada', admin_email => 'ada@one.example', team_members => [ { name => 'Tim', email => $email } ] );
        is_deeply $result->{errors}, ['Give an email address for Tim.'], 'nor for a member';
    }
    is count_users(), $before;
    is sign_up( 'rowhouse', admin_name => 'Ada', admin_email => 'ada@one.example', team_members => [ { name => '', email => '' } ] )->{next_step}, 'complete', 'an empty row is nobody';
};

subtest 'two accounts that differ only in capitals, and a third way to write it' => sub {
    for ( [ 'two_a', 'two@one.example' ], [ 'two_b', 'Two@one.example' ] ) {
        my $id = $db->insert( 'users', { username => $_->[0] }, { returning => 'id' } )->hash->{id};
        $db->insert( 'user_profiles', { user_id => $id, email => $_->[1], name => $_->[0] } );
    }
    local $SIG{__WARN__} = sub { };    # that neither is used is logged
    is sign_up( 'twohouse', admin_name => 'Tess', admin_email => 'TWO@one.example', admin_username => 'two_a' )->{next_step}, 'complete';
    my ($made) = members('twohouse')->@*;
    is $made->[1], 'TWO@one.example', 'nobody is found, so it gets an account';
    unlike $made->[0], qr/\Atwo_[ab]\z/, 'with a free username';
    is sign_up( 'twoteam', admin_name => 'Ada', admin_email => 'ada@one.example', team_members => [ { name => 'Tess', email => 'tWO@one.example' } ] )->{next_step}, 'complete', 'and so does a member';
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
        is_deeply { map { $_->[0] => $_->[1] } $db->query("SELECT r.username, u.user_type FROM $was\_led.users u JOIN users r ON r.id = u.id")->arrays->@* }, \%want, 'and the same one in the schema of the tenant';
    }
    is $USER->find( $db, { id => $old{$_}->id } )->user_type, $_, "the $_ account itself is as it was" for keys %old;
};

subtest 'every new tenant has an admin' => sub {
    is sign_up( 'listhouse', admin_name => 'Lee', admin_email => 'lee@one.example', admin_username => 'lee', admin_user_type => 'staff' )->{next_step}, 'complete';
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
    my $said   = { errors => ['An account with that username or email already exists. Please log in instead.'] };
    is_deeply $result, $said, 'a username that is taken';
    is_deeply $step->process( $db, { action => 'create_account', username => $_, name => 'Pat', email => 'CHRIS@two.example' }, {} ), $said, "an address that is, with $_" for qw( chris free );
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
    is $USER->username_for_email( $db, 'chris@x.example', schema => 'freehouse' ), 'chris', 'and only with those';
    is $USER->username_for_email( $db, 'ada@x.example', schema => 'teamhouse' ), 'ada3';
};

done_testing;
