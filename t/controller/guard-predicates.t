#!/usr/bin/env perl
# ABOUTME: Guard predicates answer who may reach a route without rendering; the require_* wrappers render today's refusals.
# ABOUTME: Named guards read the requester they are given, fail closed on unknown names, and now front /messages and /waitlist/status.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use experimental qw(signatures);
use lib qw(lib t/lib);

use Test::More;
use Test::Exception;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as );
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::Guard qw( guarded );

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;

my $platform = Registry::DAO::Tenant->platform($db);
my $alex     = $platform->primary_user($db);

my $made = 0;

sub tenant ( $slug, %opt ) {
    return Registry::DAO::Tenant->provision( $db, { name => $opt{name} // $slug, slug => $slug, users => [] } );
}

sub member ( $tenant, $role ) {
    my $n    = ++$made;
    my $user = Registry::DAO::User->create( $db, {
        username => "guard_$role$n", name => "Guard $role", user_type => 'admin', email => "guard_$role$n\@guard.test",
    } );
    $tenant->add_user( $db, $user, 0, $role );
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $tenant->slug, $user->id );
    return $user;
}

my $studio = tenant('guardstudio');
my %as     = map { $_ => member( $studio, $_ ) } qw( admin staff parent student );
my $host   = 'guardstudio.localhost';

# A controller for one request to $host, signed in as $user (or nobody), with no route run.
sub controller_for ( $host, $user = undef, %req ) {
    my $c = Test::Registry::Mojo->new('Registry')->app->build_controller;
    $c->req->headers->host($host);
    $c->req->headers->header( $_ => $req{headers}{$_} ) for keys %{ $req{headers} // {} };
    $c->req->url->parse( $req{url} // '/' );
    if ($user) {
        my $stashed = { id => $user->id, username => $user->username, name => $user->name };
        $c->stash( current_user => $stashed );
        $stashed->{role} = $c->tenant_role // '';
    }
    return $c;
}

sub rendered_nothing ( $c, $name ) {
    ok !defined $c->res->code && !length $c->res->body && !$c->stash('mojo.finished'), "$name rendered nothing";
}

sub app_as ($user = undef) {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    authenticate_as( $t, $user ) if $user;
    return $t;
}

subtest 'predicates answer and render nothing' => sub {
    my %expect = (
        #              has_role(admin) (admin,staff) platform_admin operator on_platform
        admin   => [ $host,      1, 1, 0, 0, 0 ],
        staff   => [ $host,      0, 1, 0, 0, 0 ],
        parent  => [ $host,      0, 0, 0, 0, 0 ],
        student => [ $host,      0, 0, 0, 0, 0 ],
        alex    => [ 'localhost', 1, 1, 1, 1, 1 ],
    );
    for my $who ( sort keys %expect ) {
        my ( $h, @want ) = @{ $expect{$who} };
        my $c = controller_for( $h, $who eq 'alex' ? $alex : $as{$who} );
        is_deeply [
            $c->has_role('admin'), $c->has_role( 'admin', 'staff' ), $c->is_platform_admin,
            $c->is_operator, $c->request_on_platform,
        ], \@want, "$who on $h answers as its role";
        rendered_nothing( $c, "asking for $who" );
    }
};

subtest 'require_* render todays refusals' => sub {
    my $parent = controller_for( $host, $as{parent} );
    ok !$parent->require_role('admin'), 'require_role refuses a parent';
    is $parent->res->code, 403, 'with a 403';
    like $parent->res->body, qr/data-refusal/, 'and the 403 page';

    my $json = controller_for( $host, $as{admin}, headers => { Accept => 'application/json' } );
    ok !$json->require_platform_admin, 'require_platform_admin refuses a tenant admin';
    is $json->res->code, 403, 'with a 403';
    like $json->res->body, qr/"error":"Forbidden"/, 'as JSON to a JSON client';

    my $op = controller_for( $host, $as{admin} );
    ok !$op->require_operator, 'require_operator refuses a tenant admin';
    is $op->res->code, 403, 'with a 403';

    my $anon = controller_for($host);
    ok !$anon->require_role('admin'), 'require_role refuses nobody';
    is $anon->res->code, 302, 'by sending them to sign in';
    like $anon->res->headers->location, qr{/auth/login\z}, 'at the login page';

    my $alex_c = controller_for( 'localhost', $alex );
    ok $alex_c->require_platform_admin && $alex_c->require_operator && $alex_c->require_role('admin'),
        'the platform admin passes each on the platform';
    rendered_nothing( $alex_c, 'admitting the platform admin' );

    my $t = app_as( $as{parent} );
    $t->get_ok( '/admin/people', { Host => $host } )->status_is(403)->element_exists('main [data-refusal]');
    $t->get_ok( '/admin/people', { Host => $host, Accept => 'application/json' } )->status_is(403)
      ->json_is( '/error' => 'Forbidden' );
    $t = app_as( $as{staff} );
    $t->get_ok( '/admin/brand', { Host => $host } )->status_is( 403, 'staff are refused the admin-only group' );
    $t->get_ok( '/teacher/', { Host => $host } )->status_is( 302, 'and served the teacher group' )
      ->header_unlike( Location => qr{/auth/login}, 'which sends them to their home, not to sign in' );
    $t = app_as( $as{admin} );
    $t->get_ok( '/platform/tenants', { Host => $host } )->status_is( 403, 'a tenant admin is refused the platform group' );
    $t->get_ok( '/platform/revenue', { Host => $host } )->status_is( 403, 'and the operator group' );
    $t = app_as($alex);
    $t->get_ok('/platform/tenants')->status_is( 302, 'the platform admin passes the platform group' )
      ->header_is( Location => '/platform-tenants', 'to its page' );
    $t->get_ok('/platform/revenue')->status_is( 302, 'and the operator group' )
      ->header_is( Location => '/platform-revenue', 'to its page' );
    $t = app_as();
    $t->get_ok( '/admin/people', { Host => $host } )->status_is(302)->header_like( Location => qr{/auth/login\z} );
    $t->get_ok( '/admin/people', { Host => $host, Accept => 'application/json' } )->status_is(401);
};

subtest 'anonymous answers false everywhere' => sub {
    my @warnings;
    local $SIG{__WARN__} = sub { push @warnings, @_ };
    for my $requester ( {}, { user => undef, role => undef, tenant => undef },
        { user => undef, role => 'admin', tenant => 'registry' }, { user => {}, role => 'admin', tenant => 'guardstudio' } )
    {
        for my $name ( sort grep { $_ ne 'request_on_platform' } keys %Registry::Guard::GUARD ) {
            is $Registry::Guard::GUARD{$name}->( $db, $requester ), 0, "$name answers false for nobody";
        }
    }
    for my $h ( $host, 'localhost' ) {
        my $c = controller_for($h);
        is_deeply [ $c->has_role('admin', 'staff', 'parent', 'student', ''), $c->is_platform_admin, $c->is_operator ],
            [ 0, 0, 0 ], "nobody on $h holds a role or a platform right";
        is $c->allows($_), 0, "nobody on $h passes $_" for sort grep { $_ ne 'request_on_platform' } keys %Registry::Guard::GUARD;
        rendered_nothing( $c, "asking for nobody on $h" );
    }
    is_deeply \@warnings, [], 'and nothing warned';
};

subtest 'explicit requester wins over stash' => sub {
    my $c     = controller_for( $host, $as{admin} );
    my $staff = { user => { id => $as{staff}->id }, role => 'staff', tenant => 'guardstudio' };
    is $c->allows('admin'), 1, 'the stash holds an admin';
    is $c->allows( 'admin', $staff ), 0, 'a staff requester passed in is not one';
    is $c->allows( 'admin_or_staff', $staff ), 1, 'and answers as staff';
    is $Registry::Guard::GUARD{admin}->( $db, $staff ), 0, 'as the predicate itself answers';
    is_deeply $c->requester, { user => $c->stash('current_user'), role => 'admin', tenant => 'guardstudio' },
        'the controller requester is read from the request';

    my $alex_req = { user => { id => $alex->id }, role => 'admin', tenant => 'registry' };
    is $c->allows( 'platform_admin', $alex_req ), 1, 'a platform admin passed in is one, whoever the stash holds';
    is $c->allows( 'request_on_platform', $alex_req ), 1, 'and on the platform';
    rendered_nothing( $c, 'asking with an explicit requester' );
};

subtest 'platform predicate ignores imitations' => sub {
    my $mimic = tenant( 'registryplatform', name => $platform->name );
    my $admin = member( $mimic, 'admin' );

    is Registry::Guard::request_on_platform( $db, { tenant => 'registry' } ), 1, 'the platform row is the platform';
    is Registry::Guard::request_on_platform( $db, { tenant => 'registryplatform' } ), 0,
        'a tenant with the platform name and a slug starting with its slug is not';
    is Registry::Guard::request_on_platform( $db, { tenant => 'no_such_tenant' } ), 0, 'nor is a slug with no row';
    is controller_for( 'registryplatform.localhost', $admin )->request_on_platform, 0, 'nor a request on its host';

    my %spoof = (
        'an X-As-Tenant header'    => { headers => { 'X-As-Tenant' => 'registry' } },
        'an as-tenant cookie'      => { headers => { Cookie => 'as-tenant=registry' } },
        'a forwarded host'         => { headers => { 'X-Forwarded-Host' => 'localhost', 'X-Forwarded-Server' => 'localhost' } },
        'tenant query parameters'  => { url => '/?tenant=registry&as_tenant=registry&workflow=registry' },
    );
    for my $how ( sort keys %spoof ) {
        for my $who ( [ 'the tenant admin', $as{admin} ], [ 'nobody', undef ] ) {
            my $c = controller_for( $host, $who->[1], %{ $spoof{$how} } );
            is $c->request_on_platform, 0, "$who->[0] on a tenant host with $how is not on the platform";
            is $c->allows('request_on_platform'), 0, '  nor through the named guard';
        }
    }
    is controller_for( 'localhost', undef )->request_on_platform, 1, 'the platform host is on the platform';
};

subtest 'tenant roles gain no platform rights' => sub {
    my $admin = controller_for( $host, $as{admin} );
    is $admin->is_platform_admin, 0, 'a tenant admin is not a platform admin';
    is $admin->is_operator, 0, 'nor an operator';
    is $admin->allows($_), 0, "nor passes $_" for qw( platform_admin operator request_on_platform );

    my $staff = controller_for( $host, $as{staff} );
    is $staff->allows('admin'), 0, 'staff do not pass admin';
    is $staff->has_role('admin'), 0, 'nor hold the admin role';
    is $staff->allows($_), 0, "nor pass $_" for qw( platform_admin operator );

    for my $role (qw( parent student )) {
        my $c = controller_for( $host, $as{$role} );
        is $c->allows($_), 0, "a $role does not pass $_" for qw( admin admin_or_staff platform_admin operator );
    }
    is controller_for( $host, $as{student} )->allows('parent_admin_staff'), 0, 'a student is no parent';
};

subtest 'unknown guard fails closed' => sub {
    throws_ok { guarded('no_such_guard') } qr/No guard named 'no_such_guard'/, 'guarded dies at route setup';
    throws_ok { guarded(undef) } qr/No guard named/, 'as it does for no name';
    my $c = controller_for( 'localhost', $alex );
    ok !eval { $c->allows('no_such_guard') }, 'asking an unknown guard never admits, even the platform admin';
    ok !eval { $c->require_guard('no_such_guard') }, 'nor does requiring one';
};

subtest 'new under guards keep todays refusals' => sub {
    my $outsider = Registry::DAO::User->create( $db, {
        username => 'guard_outsider', name => 'Outsider', user_type => 'parent', email => 'outsider@guard.test',
    } );

    my $t = app_as();
    for my $path (qw( /messages /messages/unread_count /waitlist/status )) {
        $t->get_ok( $path, { Host => $host } )->status_is( 302, "nobody is sent from $path" )
          ->header_like( Location => qr{/auth/login\z}, 'to sign in' );
    }

    for my $role (qw( parent admin staff )) {
        app_as( $as{$role} )->get_ok( '/messages', { Host => $host } )->status_is( 200, "a $role is served /messages" );
    }
    app_as( $as{student} )->get_ok( '/messages', { Host => $host } )->status_is( 403, 'a student is refused /messages' )
      ->element_exists('main [data-refusal]');
    app_as($outsider)->get_ok( '/messages', { Host => $host } )->status_is( 403, 'as is a user with no role here' );
    app_as( $as{student} )->post_ok( '/messages/00000000-0000-0000-0000-000000000000/mark_read', { Host => $host } )
      ->status_is( 403, 'and every route under it' );

    for my $who ( [ parent => $as{parent} ], [ student => $as{student} ], [ outsider => $outsider ] ) {
        app_as( $who->[1] )->get_ok( '/waitlist/status', { Host => $host } )
          ->status_is( 200, "a signed-in $who->[0] is still served /waitlist/status" );
    }
};

done_testing;
