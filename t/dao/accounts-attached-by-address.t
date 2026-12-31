#!/usr/bin/env perl
# ABOUTME: An account is attached to a tenant by its email address only. Its username is the first name of whoever it is,
# ABOUTME: which others may have too, and a username that is sent is not used. Signup answers alike for every address.
use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Fork qw( forget_inherited_handles reap );
use POSIX ();
use Time::HiRes qw( sleep time );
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
my ($offer)  = Registry::DAO::WorkflowSteps::TenantPayment::platform_offers_to_tenants($db)->@*;

# More tenants are made here than a day has places for.
$db->query( q{UPDATE resources SET limits = jsonb_set(limits, '{0,units}', '1000') WHERE name = 'new studio signup'} );

# The step $slug of the workflow, answered with $form by a run that holds $data.
my sub answered ( $there, $workflow, $slug, $data, $form ) {
    my $run = Registry::DAO::WorkflowRun->create( $there, { workflow_id => $workflow->id, data => $data } );
    return $workflow->get_step( $there, { slug => $slug } )->process( $there, $form, $run );
}

# Presses the button of a signup's review page.
my sub sign_up_on ( $there, $slug, %data ) {
    return answered( $there, $signup, 'review', { name => $slug, subdomain => $slug, selected_offer_version => $offer->{id}, %data }, { terms_accepted => 1 } );
}
my sub sign_up (@of) { return sign_up_on( $db, @of ) }

# Who belongs to the tenant: [ username, email, role ], the primary admin first.
my sub members ($slug) {
    return $db->query( q{SELECT u.username, p.email, tu.role FROM tenant_users tu JOIN tenants t ON t.id = tu.tenant_id
        JOIN users u ON u.id = tu.user_id JOIN user_profiles p ON p.user_id = u.id
        WHERE t.slug = ? ORDER BY tu.is_primary DESC, u.username, p.email COLLATE "C"}, $slug )->arrays->to_array;
}

my $chris = make( 'chris', 'chris@two.example' );

subtest 'team members get accounts of their own' => sub {
    my $result = sign_up( 'teamhouse', admin_name => 'Ada', admin_email => 'ada@one.example',
        team_members => [ map { { name => $_->[0], email => $_->[1] } }
            [ 'Chris One', 'chris@one.example' ], [ 'Chris Three', 'Chris@three.example' ], [ 'Ada Too', 'ada@three.example' ] ] );
    is $result->{next_step}, 'complete', 'the tenant is made' or diag explain $result;
    is_deeply members('teamhouse'), [
        [ 'Ada', 'ada@one.example', 'admin' ],
        [ 'Ada', 'ada@three.example', 'staff' ],
        [ 'Chris', 'Chris@three.example', 'staff' ],
        [ 'Chris', 'chris@one.example', 'staff' ],
    ], 'each with the address that was given, and two of the same first name beside each other';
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

subtest 'a username that is sent all the same is not used' => sub {
    # As a page of the release before sends it, which asks for one.
    my $n = 0;
    for my $sent ( 'chris', ' My Name ', 'x' x 256, '', ['a list'] ) {
        my $slug   = 'sent' . ++$n;
        my $result = sign_up( $slug, admin_name => 'New Person', admin_email => "$slug\@one.example", admin_username => $sent,
            team_members => [ { name => 'Tim Taylor', email => "tim.$slug\@one.example", username => $sent } ] );
        is $result->{next_step}, 'complete', 'and is no error' or diag explain $result;
        is_deeply [ map { $_->[0] } members($slug)->@* ], [ 'New', 'Tim' ];
        is_deeply [ sort map { $_->{username} } values copies($slug)->%* ], [ 'New', 'Tim' ], 'nor in the schema of the tenant';
    }
};

subtest 'signup answers the same whether an address has an account or not' => sub {
    make( 'known', 'known@old.example', phone => '555-1234', data => '{"private":"note"}', birth_date => '1980-01-01', grade => '5' );
    $db->query( q{UPDATE users SET email_verified_at = now(), finances = true, deactivated_at = now(), passhash = 'x' WHERE username = 'known'} );
    my ( $n, @answers ) = (0);
    for my $email ( 'KNOWN@old.example', 'unknown@old.example' ) {
        my %answer;
        for my $name ( 'Name known', 'Somebody Else' ) {
            my $slug   = 'same' . ++$n;
            my $result = sign_up( $slug, admin_name => $name, admin_email => $email );
            $answer{"admin $name"} = { ( map { $_ => $result->{$_} } qw( next_step errors tenant_created ) ), copy => copies($slug)->{$email} };
            is_deeply $answer{"admin $name"}{copy}, copy_of( $name, $email, $name =~ s/ .*//r, 'admin', 0 ), 'the tenant holds what was typed';
        }
        my $slug = 'same' . ++$n;
        $answer{member} = [ sign_up( $slug, admin_name => 'Ada', admin_email => 'ada@one.example',
            team_members => [ { name => 'Typed', email => $email, user_type => 'staff' } ] )->{next_step}, copies($slug)->{$email} ];
        is_deeply $answer{member}[1], copy_of( 'Typed', $email, 'Typed', 'staff', 1 ), 'a member is not invited yet';
        for my $wrong ( [ user_type => 'bogus' ], [ user_type => 'parent' ], [ name => 'x' x 256 ] ) {
            push $answer{wrong}->@*, sign_up( 'wrong', admin_name => 'Typed', admin_email => $email,
                team_members => [ { name => 'Tim', email => 'tim@old.example', @$wrong } ] );
        }
        push $answer{wrong}->@*, sign_up( 'wrong', admin_name => 'x' x 256, admin_email => $email );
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
        my $result = sign_up( 'emptyhouse', admin_name => 'Ada', admin_email => $email );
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
    is sign_up( 'twohouse', admin_name => 'Tess', admin_email => 'TWO@one.example' )->{next_step}, 'complete';
    my ($made) = members('twohouse')->@*;
    is $made->[1], 'TWO@one.example', 'nobody is found, so it gets an account';
    is $made->[0], 'Tess', 'of its own';
    is sign_up( 'twoteam', admin_name => 'Ada', admin_email => 'ada@one.example', team_members => [ { name => 'Tess', email => 'tWO@one.example' } ] )->{next_step}, 'complete', 'and so does a member';
};

subtest 'whoever has the address is attached, whatever name was typed' => sub {
    is sign_up( 'chrishouse', admin_name => 'Ada', admin_email => 'CHRIS@two.example' )->{next_step}, 'complete';
    is_deeply [ map { $_->[0] } members('chrishouse')->@* ], ['chris'], 'and keeps the username it has';
};

subtest 'the role is the one chosen at signup, not that of the account elsewhere' => sub {
    my %old = map { $_ => make( "old_$_", "$_\@old.example", user_type => $_ ) } qw( parent student staff admin );
    for my $was (qw( parent student staff admin )) {
        my $result = sign_up( "$was\_led", admin_name => 'Old', admin_email => "$was\@old.example", admin_user_type => 'staff',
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
    is sign_up( 'listhouse', admin_name => 'Lee', admin_email => 'lee@one.example', admin_user_type => 'staff' )->{next_step}, 'complete';
    my $parent = make( 'solo_parent', 'solo@one.example', user_type => 'parent' );
    Registry::DAO::Tenant->provision( $db, { name => 'Direct', slug => 'directhouse', users => [$parent] } );
    is members($_)->[0][2], 'admin', $_ for qw( listhouse directhouse );
};

subtest 'an account made in a checkout' => sub {
    my $step = Registry::DAO::WorkflowSteps::AccountCheck->new( id => 1, slug => 'account', workflow_id => 1, description => 'x', class => 'x' );
    my $before = count_users();
    my @warned;
    local $SIG{__WARN__} = sub { push @warned, @_ };
    my sub answer (%form) { return $step->process( $db, { action => 'create_account', name => 'Pat', %form }, {} ) }
    is_deeply answer( email => 'CHRIS@two.example', @$_ ), { errors => ['An account with that email already exists. Please log in instead.'] },
        'an address that is taken' for [], [ username => 'free' ];
    is_deeply answer(@$_), { errors => ['Email is required'] }, 'no address' for [], [ email => ' ' ];
    is count_users(), $before, 'no account is made';
    is answer( email => 'pat@one.example', username => 'chris' )->{redirect}, '/auth/magic-link-sent', 'a username that somebody has is no error';
    is $USER->find( $db, { email => 'pat@one.example' } )->username, 'Pat', 'and is not used';
    is answer( email => 'nameless@one.example', name => undef )->{redirect}, '/auth/magic-link-sent', 'nor is a name needed';
    is $USER->find( $db, { email => 'nameless@one.example' } )->username, 'nameless';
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
    make( 'Platform', 'someone@else.example' );
    $db->query( q{DELETE FROM tenant_users WHERE tenant_id = (SELECT id FROM tenants WHERE slug = 'registry')} );
    my $platform = Registry::DAO::Tenant->bootstrap_platform( $db,
        { PLATFORM_STRIPE_ACCOUNT_ID => 'acct_test1', PLATFORM_STRIPE_READY => 'false', PLATFORM_ADMIN_EMAIL => 'boss@platform.example' } );
    is_deeply members('registry'), [ [ 'Platform', 'boss@platform.example', 'admin' ] ], 'is made, though somebody has the username';
};

# Each way that an account is made in a tenant, by somebody of that name and address.
$dao->import_workflows( ['workflows/user-creation.yml'] );
my ($locations) = Registry::DAO::Workflow->find( $db, { slug => 'location-management' } );
my ($people)    = Registry::DAO::Workflow->find( $db, { slug => 'user-creation' } );
my %WAYS = (
    'a checkout' => sub ( $there, $name, $email ) {
        my $step = Registry::DAO::WorkflowSteps::AccountCheck->new( id => 1, slug => 'account', workflow_id => 1, description => 'x', class => 'x' );
        return $step->process( $there, { action => 'create_account', name => $name, email => $email }, {} );
    },
    'the people page' => sub ( $there, $name, $email ) {
        return answered( $there, $people, 'complete', { name => $name, email => $email, user_type => 'staff' }, {} );
    },
    'a location' => sub ( $there, $name, $email ) {
        return answered( $there, $locations, 'select-contact', { location_pending => { name => "At $email", address_info => {}, time_zone => 'America/New_York' } },
            { contact_mode => 'new', contact_name => $name, contact_email => $email } );
    },
    'a signup' => sub ( $there, $name, $email ) { return sign_up_on( $there, $email =~ s/\W/_/gr, admin_name => $name, admin_email => $email ) },
);

subtest 'two people with the same first name, however their accounts are made' => sub {
    for my $way ( sort keys %WAYS ) {
        my $tag = $way =~ s/\W//gr;
        for my $name ( 'Maria Lopez', 'Maria Keller' ) {
            my $email  = lc( $name =~ s/ /./r ) . "\@$tag.example";
            my $result = $WAYS{$way}->( $db, $name, $email );
            ok !$result->{errors}, "$way: $name gets one" or diag explain $result;
            is $USER->find( $db, { email => $email } )->username, 'Maria', 'and is Maria';
        }
    }
    is sign_up( 'mariahouse', admin_name => 'Maria Lopez', admin_email => 'lopez@maria.example',
        team_members => [ { name => 'Maria Keller', email => 'keller@maria.example' } ] )->{next_step}, 'complete', 'a signup for the admin and the team';
    is_deeply [ map { $_->{username} } values copies('mariahouse')->%* ], [ 'Maria', 'Maria' ], 'in the schema of the tenant too';
};

subtest 'two people with the same first name at the same moment' => sub {
    for my $way ( sort keys %WAYS ) {
        my $tag = $way =~ s/\W//gr;
        # Neither can write its account before both are about to.
        my $gate = Registry::DAO->new( url => $tdb->uri )->db;
        my $tx   = $gate->begin;
        $gate->query('LOCK TABLE registry.users IN SHARE ROW EXCLUSIVE MODE');
        my @pids = map {
            my $who = $_;
            my $pid = fork // die "fork: $!";
            unless ($pid) {
                my $ok = eval {
                    forget_inherited_handles();
                    my $result = $WAYS{$way}->( Registry::DAO->new( url => $tdb->uri )->db, "Nora \u$who", "$who\@$tag.example" );
                    $result->{errors} ? die "$result->{errors}->@*\n" : 1;
                } or print STDERR $@;
                POSIX::_exit( $ok ? 0 : 1 );
            }
            $pid;
        } qw( ash elm );
        my $waiting = 0;
        for ( my $until = time + 20 ; $waiting < 2 && time < $until ; sleep 0.02 ) {
            $waiting = $db->query( q{SELECT count(*) FROM pg_stat_activity WHERE datname = current_database() AND wait_event_type = 'Lock'} )->array->[0];
        }
        is $waiting, 2, "$way: both are under way";
        $tx->commit;
        for my $pid (@pids) { reap($pid); is $?, 0, 'and one gets an account' }
        is $USER->find( $db, { email => "$_\@$tag.example" } )->username, 'Nora', "$_ is Nora" for qw( ash elm );
    }
};

done_testing;
