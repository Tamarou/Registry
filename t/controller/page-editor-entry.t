#!/usr/bin/env perl
# ABOUTME: The way into the page editor: who may open it and post to it, that a link does nothing there, and that its one step waits.
# ABOUTME: Only the platform has it. A tenant here has it from the test, and no offer, sweep or workflow of its own gives it to one.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);

use Mojo::File qw(path);
use Mojo::JSON qw(encode_json);
use Mojo::URL;
use Test::More;
use Test::Registry::Audiences;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows tenant_authored_row );
use Test::Registry::Mojo;
use Test::Registry::OperatorRight qw(grant_in_schema);
use Test::Registry::PageEditor qw(give_page_editor);
use Test::Registry::SoloVersion qw(accept_solo);
use Registry::DAO::Tenant;
use Registry::DAO::ThemePage;
use Registry::DAO::ThemeSettings;
use Registry::DAO::User;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::PageReader;
use Registry::Theme;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

# What a form of the editor asks for, and a word that it never has.
my @DO = qw( save put-back start-again use-shipped use-own no-such-word );

# Text to look for later. No token holds it, because tokens are hexadecimal.
my $PLANTED = 'xyzzy planted words';

my $platform  = Registry::DAO::Tenant->platform($db);
my $audiences = Test::Registry::Audiences->new( db => $db, slug => 'clayhouse' );
my $tenant    = $audiences->tenant;
give_page_editor( $dao, $tenant );

# A signed-in client for $user, or a visitor's, which follows no redirect.
my sub client ( $user = undef ) {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    authenticate_as( $t, $user ) if $user;
    return $t;
}

# A tenant with an admin and Solo, or nothing, accepted: ( tenant, admin ).
my sub another_tenant ( $slug, %with ) {
    my $made = Registry::DAO::Tenant->provision( $db, { name => "Tenant $slug", slug => $slug, users => [] } );
    accept_solo( $db, $made ) if $with{solo};
    my $admin = Registry::DAO::User->create( $db, { username => "${slug}_admin", name => 'An Admin', user_type => 'admin', email => "admin\@$slug.test" } );
    $made->add_user( $db, $admin, 0, 'admin' );
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $slug, $admin->id );
    return ( $made, $admin );
}

my ( $other, $others_admin ) = another_tenant( 'glasshouse', solo => 1 );

# Who has the editor, each on the host of its own: [ who, client, host, schema ].
my @LET_IN = (
    [ 'an admin of the tenant', $audiences->client('tenant admin'),   $audiences->tenant_host,   'clayhouse' ],
    [ "the platform's admin",   $audiences->client('platform admin'), $audiences->platform_host, 'registry' ],
);

# Everyone else: [ who, client, headers of the request ].
my $AT_TENANT = { Host => $audiences->tenant_host };
my @KEPT_OUT  = (
    [ "the platform's admin at the tenant's address", $audiences->client('platform admin'),    $AT_TENANT ],
    [ 'an operator who acts as the tenant',           $audiences->client('platform admin'),    { Host => $audiences->platform_host, 'X-As-Tenant' => 'clayhouse' } ],
    [ 'staff',                                        $audiences->client('tenant staff'),      $AT_TENANT ],
    [ 'a parent',                                     $audiences->client('tenant parent'),     $AT_TENANT ],
    [ 'a student',                                    $audiences->client('tenant student'),    $AT_TENANT ],
    [ "another tenant's admin",                       client($others_admin),                   $AT_TENANT ],
    [ "another tenant's admin at the platform",       client($others_admin),                   { Host => $audiences->platform_host } ],
    [ 'a visitor',                                    $audiences->client('visitor, tenant'),   $AT_TENANT ],
    [ 'a visitor at the platform',                    $audiences->client('visitor, platform'), { Host => $audiences->platform_host } ],
);

# A page of the tenant's own and one of the platform's, so that there is something to lose.
for my $schema (qw( clayhouse registry )) {
    my $sdb = $dao->connect_schema($schema)->db;
    Registry::DAO::ThemeSettings->save( $sdb, { version => 1, is_own => 1 } );
    $sdb->insert( 'theme_pages', { page => 'tenant-storefront/program-listing', source => "# Ours\n\n``` program-list\n```\n",
        base_version => 1, saved_by => $platform->primary_user($db)->id } );
}

# What the editor could change, in both schemas.
my sub stored () {
    return { map { my $table = $_; $table => $db->query("SELECT to_jsonb(x)::text FROM $table x ORDER BY 1")->arrays->flatten->to_array }
            map { ( "$_.theme_pages", "$_.theme_settings" ) } qw( clayhouse registry ) };
}

# The runs of the editor in $schema, newest first.
my sub runs ($schema) {
    return $db->query( qq{SELECT r.* FROM "$schema".workflow_runs r JOIN "$schema".workflows w ON w.id = r.workflow_id
                          WHERE w.slug = 'page-editor' ORDER BY r.created_at DESC, r.id} )->expand->hashes->to_array;
}

my sub meters () { return $db->query('SELECT count(*) FROM registry.metering_events')->array->[0] }

# The answer is the editor's page.
my sub editor_ok ( $t, $what ) {
    $t->status_is( 200, "$what: the editor opens" )->text_is( 'main h1' => 'Pages', "$what: with its heading" )
        ->element_exists( 'body[data-layout="app"] [data-page-editor="list"]', "$what: Registry's own page, on the shell" );
    return $t;
}

# The answer is a refusal: a visitor is sent to sign in, and anyone else gets the page that says so, which
# is not what a bad token gets.
my sub refused_ok ( $t, $who, $what ) {
    if ( $who =~ /visitor/ ) {
        $t->status_is( 302, "$what: sent away" )->header_like( Location => qr{/auth/login\z}, "$what: to sign in" );
    }
    else { $t->status_is( 403, "$what: refused" )->element_exists( '[data-refusal]', "$what: as a person" ) }
    return $t->element_exists_not( '[data-page-editor]', "$what: and sees nothing of the editor" );
}

subtest 'who may open it' => sub {
    for (@LET_IN) {
        my ( $who, $t, $host ) = @$_;
        editor_ok( $t->get_ok( '/page-editor' => { Host => $host } ), $who );
    }
    my $address = '/page-editor/' . runs('clayhouse')->[0]{id} . '/pages';
    my $before  = [ map { scalar runs($_)->@* } qw( clayhouse registry ) ];
    for (@KEPT_OUT) {
        my ( $who, $t, $headers ) = @$_;
        refused_ok( $t->get_ok( '/page-editor' => $headers ), $who, $who );
        refused_ok( $t->get_ok( $address => $headers ), $who, "$who, at a run's address" );
    }
    is_deeply [ map { scalar runs($_)->@* } qw( clayhouse registry ) ], $before, 'and no run was started for any of them';
};

subtest 'who may post to it' => sub {
    my $before = stored();
    for (@LET_IN) {
        my ( $who, $t, $host, $schema ) = @$_;
        my ($run) = runs($schema)->@*;
        for my $do (@DO) {
            editor_ok( $t->post_ok( "/page-editor/$run->{id}/pages" => { Host => $host } => form => { do => $do, source => $PLANTED } ), "$who, $do" );
        }
        my ($after) = runs($schema)->@*;
        is $after->{id}, $run->{id}, "$who: in the same run";
        unlike $after->{data} && encode_json( $after->{data} ), qr/xyzzy/, 'which holds nothing that was sent';
    }

    my $address = '/page-editor/' . runs('clayhouse')->[0]{id} . '/pages';
    for (@KEPT_OUT) {
        my ( $who, $t, $headers ) = @$_;
        for my $do (@DO) {

            # The token that the client's own session has: a refusal must not be one of the token.
            $t->get_ok( '/' => $headers );
            refused_ok( $t->post_ok( $address => $headers => form => { do => $do, source => $PLANTED } ), $who, "$who, $do" );
        }
    }

    # The step asks too, because a workflow that a tenant makes may have it, for whomever that workflow lets in.
    my $in_tenant = $dao->connect_schema('clayhouse')->db;
    my $own       = tenant_authored_row( $in_tenant, 'our-pages', { slug => 'pages', description => 'x', class => 'Registry::DAO::WorkflowSteps::PageEditor' } );
    $in_tenant->update( 'workflows', { roles => [qw( admin staff )] }, { id => $own->id } );
    $audiences->client('tenant staff')->get_ok( '/our-pages' => $AT_TENANT );
    refused_ok( $audiences->client('tenant staff'), 'staff', "staff, whom a workflow of the tenant's own lets in" );

    my $step = Registry::DAO::Workflow->find( $in_tenant, { slug => 'page-editor' } )->first_step($in_tenant);
    my %person = map { $_->[0] => { id => $_->[1]->id, role => 'admin', user_type => 'admin' } } grep { $_->[1] } $audiences->audiences;
    is eval { $step->process( $in_tenant, { user => $person{'tenant admin'} } )->{template_data}{screen}{name} }, 'list', 'the step answers an admin';
    for my $who ( 'platform admin', 'tenant staff', 'tenant parent', 'tenant student', 'nobody' ) {
        ok !eval { $step->process( $in_tenant, { do => 'save', $person{$who} ? ( user => $person{$who} ) : () } ); 1 }, "and not: $who";
        isa_ok $@, 'Registry::Refusal', 'what it dies with';
    }
    is_deeply stored(), $before, 'nothing stored has changed';
};

subtest 'a link changes nothing' => sub {
    my $page = 'tenant-storefront/program-listing';

    # An earlier version in both schemas, to be put back.
    my %earlier = map {
        $_ => $dao->connect_schema($_)->db->query( q{INSERT INTO theme_pages (page, source, base_version, saved_by, saved_at)
            VALUES (?, ?, 1, ?, now() - interval '1 day') RETURNING id}, $page, "# Before\n\n``` program-list\n```\n", $platform->primary_user($db)->id )->array->[0]
    } map { $_->[3] } @LET_IN;
    my $kept = [ map { $db->query("SELECT id FROM $_.theme_pages")->arrays->flatten->each } keys %earlier ];

    # What there is before the word $do: it does something only while the tenant's own pages are shown, or are not.
    my $before;
    my $set = sub ($do) {
        for my $schema ( keys %earlier ) {
            my $sdb = $dao->connect_schema($schema)->db;
            $sdb->query( 'DELETE FROM theme_pages WHERE id != ALL(?::uuid[])', $kept );
            Registry::DAO::ThemeSettings->save( $sdb, { version => 1, is_own => $do eq 'use-own' ? 0 : 1 } );
        }
        $before = stored();
    };

    # For each word that does something, a form that does it: there would be nothing to see if the step refused it.
    my $text = "# $PLANTED\n\n``` program-list\n```\n";
    my %does = (
        save          => { page => $page, source => $text, make_own => 1 },
        'put-back'    => { page => $page, make_own => 1 },
        'start-again' => { page => $page },
        'use-shipped' => {},
        'use-own'     => {},
    );
    for (@LET_IN) {
        my ( $who, $t, $host, $schema ) = @$_;
        my $newest = Registry::DAO::ThemePage->current( $dao->connect_schema($schema)->db, $page, 1 )->id;

        # What a link began, and nobody waits for, has ended once a later reading for the same tenant has.
        my $is_unchanged = sub ($what) {
            Registry::PageReader->read_p( [ { version => 1, name => $page, source => $text } ], { tenant => $schema } )->wait;
            is_deeply stored(), $before, "$what: no page and no setting has changed";
        };
        for my $do (@DO) {
            $set->($do);
            my %field = ( page => $page, source => $PLANTED, make_own => 1, revision => $earlier{$schema}, opened => $newest, ( $does{$do} // {} )->%* );
            my $link  = Mojo::URL->new('/page-editor')->query( do => $do, %field );
            for my $verb (qw( get_ok head_ok )) {
                my $had = runs($schema)->@*;
                $t->reset_session;
                $t->$verb( $link => { Host => $host } )->status_is( 200, "$who, $do, $verb: in a session without a run" );
                is scalar runs($schema)->@*, $had + 1, 'which starts one';
                $is_unchanged->("$who, $do, $verb");

                $t->$verb( $link => { Host => $host } )->status_is( 200, 'and in one that has it' );
                my ($run) = runs($schema)->@*;
                $t->$verb( Mojo::URL->new("/page-editor/$run->{id}/pages")->query( do => $do, %field ) => { Host => $host } )->status_is( 200, 'and at its address' );
                is scalar runs($schema)->@*, $had + 1, 'which start none';
                $is_unchanged->("$who, $do, $verb, with a run");
            }
        }
        my %kept = map { $_ => 1 } map { keys( ( $_->{data} // {} )->%* ) } runs($schema)->@*;
        is_deeply [ grep { $kept{$_} } qw( do page opened source make_own revision ) ], [], "$who: no run has a field of the address";
        is_deeply [ grep {/xyzzy/} map { encode_json( $_->{data} // {} ) } runs($schema)->@* ], [], 'nor anything that stood there';
    }

    # Each of those forms does it, when it is sent.
    for my $do ( sort keys %does ) {
        my ( $who, $t, $host, $schema ) = $LET_IN[0]->@*;
        $set->($do);
        my $newest = Registry::DAO::ThemePage->current( $dao->connect_schema($schema)->db, $page, 1 )->id;
        my ($run)  = runs($schema)->@*;
        $t->get_ok( '/page-editor' => { Host => $host } );
        $t->post_ok( "/page-editor/$run->{id}/pages" => { Host => $host } => form => { do => $do, opened => $newest, revision => $earlier{$schema}, $does{$do}->%* } )->status_is(200);
        isnt encode_json( stored() ), encode_json($before), "$do, by a form, changes something";
    }
    $set->('save');
};

subtest 'a post to its address starts nothing' => sub {
    for (@LET_IN) {
        my ( $who, $t, $host, $schema ) = @$_;
        my $before = [ scalar runs($schema)->@*, meters(), stored() ];
        for my $do (@DO) {
            $t->get_ok( '/page-editor' => { Host => $host } );
            $t->post_ok( '/page-editor' => { Host => $host } => form => { do => $do, source => $PLANTED } )->status_is( 405, "$who, $do" )->header_is( Allow => 'GET' );
        }
        is_deeply [ scalar runs($schema)->@*, meters(), stored() ], $before, "$who: no run more, no metering event and nothing stored";
    }
};

subtest 'every run waits at its one step' => sub {
    for (@LET_IN) {
        my ( $who, $t, $host, $schema ) = @$_;
        my $sdb = $dao->connect_schema($schema)->db;
        $t->reset_session;
        $t->get_ok( '/page-editor' => { Host => $host } );
        my @runs = runs($schema)->@*;
        my $is_waiting = sub ($when) {
            my $run = Registry::DAO::WorkflowRun->find( $sdb, { id => $runs[0]{id} } );
            ok !$run->completed($sdb), "$who, $when: the run is not completed";
            is $run->next_step($sdb)->slug, 'pages', 'and waits at its step';
        };
        $is_waiting->('after a visit');
        editor_ok( $t->post_ok( "/page-editor/$runs[0]{id}/pages" => { Host => $host } => form => { do => 'save' } ), "$who, a post" );
        $is_waiting->('after a post');
        editor_ok( $t->get_ok( '/page-editor' => { Host => $host } ), "$who, a second visit" );
        is_deeply [ map { $_->{id} } runs($schema)->@* ], [ map { $_->{id} } @runs ], 'finds the same run';
    }
};

subtest 'no tenant can get it' => sub {
    ok +Registry::DAO::Tenant->holds( $db, $platform->id, 'run:page-editor' ), 'the platform holds the right since the import';

    my ( $granted, $granted_admin ) = another_tenant( 'potshed', solo => 1 );
    grant_in_schema( $dao, 'registry', $granted->id, 'run:page-editor' );
    ok +Registry::DAO::Tenant->holds( $db, $granted->id, 'run:page-editor' ), 'one tenant is given the right to it';
    Registry::DAO::Tenant->reconcile_granted_workflows($db);
    my ( $bare, $bare_admin ) = another_tenant('barehouse');

    for ( [ 'with Solo', $other, $others_admin ], [ 'with the right too', $granted, $granted_admin ], [ 'without an offer', $bare, $bare_admin ] ) {
        my ( $which, $it, $admin ) = @$_;
        my $slug = $it->slug;
        is $db->query("SELECT count(*) FROM $slug.workflows WHERE slug = 'page-editor'")->array->[0], 0, "a tenant $which has no such workflow";
        is $db->query("SELECT count(*) FROM $slug.workflow_steps WHERE metadata::text LIKE '%page-editor%'")->array->[0], 0, 'and no menu that names it';
        my $t = client($admin);
        $t->get_ok( '/page-editor' => { Host => "$slug.localhost" } )->status_is( 404, 'its admin does not find it' );
    }
    my $home = client($others_admin)->get_ok( '/admin-dashboard' => { Host => 'glasshouse.localhost' } )->status_is(200);
    $home->element_exists( '#shell-nav a[data-menu-entry]', "a tenant's menu" )->element_exists_not( 'a[href*="page-editor"]', 'has no link to it' );

    my $in_other = $dao->connect_schema('glasshouse')->db;
    my $making   = Registry::DAO::Workflow->find( $in_other, { slug => 'workflow-creation' } );
    my $create   = Registry::DAO::WorkflowStep->find( $in_other, { workflow_id => $making->id, class => 'Registry::DAO::WorkflowSteps::CreateWorkflow' } );
    my $run      = $making->new_run($in_other);
    $run->update_data( $in_other, { name => 'Our editor', slug => 'page-editor', steps => [ { slug => 'pages' } ] } );
    is_deeply $create->process( $in_other, {}, $run )->{errors}, ['page-editor is a slug Registry already uses. Choose another slug.'], 'nor can a tenant make one of that name';
};

subtest 'no page of a tenant hides the editor' => sub {
    my @editable = Registry::Theme->version(1)->page_names->@*;
    cmp_ok scalar @editable, '>=', 2, 'there are pages that can be edited';

    # A page without a mistake for the editor itself, because one with a mistake would not be shown anyway.
    my %row = ( ( map { $_ => "``` $PLANTED\n" } @editable ), 'page-editor/pages' => "# $PLANTED\n" );
    for (@LET_IN) {
        my ( $who, $t, $host, $schema ) = @$_;
        my $sdb = $dao->connect_schema($schema)->db;
        for my $page ( sort keys %row ) {
            $sdb->insert( 'theme_pages', { page => $page, source => $row{$page}, base_version => 1, saved_by => $platform->primary_user($db)->id } );
        }
        my sub only_quoted_ok ($what) {
            editor_ok( $t, $what );
            my $dom = $t->tx->res->dom;
            is $dom->find('[data-page][data-state="attention"]')->size, scalar @editable, "$what: the list says that each page has a problem";
            $_->remove for $dom->find('[data-page]')->each;
            unlike $dom->to_string, qr/xyzzy/, "$what: and nothing of the pages is elsewhere in it";
        }
        $t->get_ok( '/page-editor' => { Host => $host } );
        only_quoted_ok($who);
        my ($run) = runs($schema)->@*;
        $t->post_ok( "/page-editor/$run->{id}/pages" => { Host => $host } => form => { do => 'save' } );
        only_quoted_ok("$who, a post");
    }
};

subtest 'a workflow of a tenant cannot use the step' => sub {
    my $before = stored();

    # As an admin makes one, from the menu on.
    my ( undef, $t, $host ) = $LET_IN[0]->@*;
    my $class = 'Registry::DAO::WorkflowSteps::PageEditor';
    $t->get_ok( '/workflow-creation' => { Host => $host } )->post_ok( '/workflow-creation' => { Host => $host } )->status_is(302);
    my $address = $t->tx->res->headers->location;
    $t->get_ok( $address => { Host => $host } )->post_ok( $address => { Host => $host } => form => { name => 'My pages', slug => 'my-pages', 'steps[0][slug]' => 'pages', 'steps[0][class]' => $class } )->status_is(302);
    $address = $t->tx->res->headers->location;
    $t->get_ok( $address => { Host => $host } )->post_ok( $address => { Host => $host } )->status_is(302);
    my $sdb  = $dao->connect_schema('clayhouse')->db;
    my $made = Registry::DAO::Workflow->find( $sdb, { slug => 'my-pages' } );
    is $made && $made->first_step($sdb)->class, $class, 'the workflow is there, with the step';

    refused_ok( $t->get_ok( '/my-pages' => { Host => $host } ), 'an admin', 'opened' );
    my $run = $db->query( 'SELECT id FROM clayhouse.workflow_runs WHERE workflow_id = ? LIMIT 1', $made->id )->array;
    ok $run, 'though it has a run';
    my %form = ( page => 'tenant-storefront/program-listing', source => "# $PLANTED\n\n``` program-list\n```\n", make_own => 1,
        opened => Registry::DAO::ThemePage->current( $sdb, 'tenant-storefront/program-listing', 1 )->id );
    $t->get_ok( '/' => { Host => $host } );
    for my $do (@DO) {
        refused_ok( $t->get_ok( "/my-pages/$run->[0]/pages" => { Host => $host } ), 'an admin', "$do, its page" );
        $t->get_ok( '/' => { Host => $host } );
        refused_ok( $t->post_ok( "/my-pages/$run->[0]/pages" => { Host => $host } => form => { do => $do, revision => $form{opened}, %form } ), 'an admin', "$do, sent" );
    }

    # The slug alone does not make it Registry's: a tenant cannot take it, and a row that has it all the same says who wrote it.
    my $step = $made->first_step($sdb);
    $sdb->query( 'UPDATE workflows SET slug = ? WHERE id = ?', 'page-editor-kept', Registry::DAO::Workflow->find( $sdb, { slug => 'page-editor' } )->id );
    $sdb->query( 'UPDATE workflows SET slug = ? WHERE id = ?', 'page-editor', $made->id );
    my ($admin) = map { $_->[1] } grep { $_->[0] eq 'tenant admin' } $audiences->audiences;
    ok !eval { $step->process( $sdb, { do => 'save', user => { id => $admin->id }, %form } ); 1 }, 'under the same slug it is refused too';
    isa_ok $@, 'Registry::Refusal', 'what it dies with';
    $sdb->query( 'DELETE FROM workflow_runs WHERE workflow_id = ?', $made->id );
    $sdb->query( q{UPDATE workflows SET slug = 'my-pages' WHERE id = ?}, $made->id );
    $sdb->query(q{UPDATE workflows SET slug = 'page-editor' WHERE slug = 'page-editor-kept'});
    is_deeply stored(), $before, 'no page and no setting has changed';
};

subtest 'the page itself asks who is there' => sub {
    my $in_tenant = $dao->connect_schema('clayhouse')->db;
    my $second    = tenant_authored_row( $in_tenant, 'our-second', { slug => 'words', description => 'x', class => 'Registry::DAO::WorkflowStep' },
        { slug => 'pages', description => 'x', class => 'Registry::DAO::WorkflowSteps::PageEditor' } );
    $in_tenant->update( 'workflows', { roles => [qw( admin staff )] }, { id => $second->id } );
    my $editor = Registry::DAO::Workflow->find( $in_tenant, { slug => 'page-editor' } );
    my $step   = $editor->first_step($in_tenant);

    # A run of the editor for each, as if nobody had asked who they are.
    my sub run_of ($who) {
        my ($user) = map { $_->[1] } grep { $_->[0] eq $who } $audiences->audiences;
        my $run = $editor->new_run( $in_tenant, { system => 1 } );
        $run->update_data( $in_tenant, { user => { id => $user->id, role => 'admin', user_type => 'admin' } } ) if $user;
        is $run->next_step($in_tenant)->slug, 'pages', "$who: the run waits at the editor's step";
        return $run;
    }

    # As a browser gets there: the first step by the workflow's address, then a form.
    my $staff = $audiences->client('tenant staff');
    $staff->post_ok( '/our-second' => $AT_TENANT )->status_is( 302, 'staff may start the workflow' );
    my $address = $staff->tx->res->headers->location;
    like $address, qr{/pages\z}, 'which leads them to its second step';
    refused_ok( $staff->get_ok( $address => $AT_TENANT ), 'staff', 'staff, at the second step' );
    $staff->content_unlike( qr/Front page|Adding or changing/, 'and nothing of its data' );

    is $step->prepare_template_data( $in_tenant, run_of('tenant admin') )->{screen}{name}, 'list', 'an admin is given the list';
    for my $who ( 'platform admin', 'tenant staff', 'tenant parent', 'tenant student', 'visitor, tenant' ) {
        my $run = run_of($who);
        ok !eval { $step->prepare_template_data( $in_tenant, $run ); 1 }, "and not: $who";
        isa_ok $@, 'Registry::Refusal', 'what it dies with';
    }
    ok !eval { $step->prepare_template_data( $in_tenant, undef ); 1 }, 'nor anyone without a run';
    isa_ok $@, 'Registry::Refusal', 'what it dies with';
    ok !eval { $second->get_step( $in_tenant, { slug => 'pages' } )->prepare_template_data( $in_tenant, run_of('tenant admin') ); 1 }, "nor an admin by a workflow of the tenant's own";
    isa_ok $@, 'Registry::Refusal', 'what it dies with';
};

subtest 'the menu has no dead entry before the import' => sub {
    my $t     = $audiences->client('platform admin');
    my $entry = '#shell-nav a[data-menu-entry="page-editor"]';
    $t->get_ok('/platform-dashboard')->status_is(200)->element_exists( $entry, 'the menu lists the editor' );

    my $file = path('workflows/page-editor.yaml')->slurp;
    my $id   = Registry::DAO::Workflow->find( $db, { slug => 'page-editor' } )->id;
    $db->query( "DELETE FROM registry.$_ WHERE workflow_id = ?", $id ) for qw( workflow_runs workflow_steps );
    $db->query( 'DELETE FROM registry.workflows WHERE id = ?', $id );
    like $db->query(q{SELECT string_agg(metadata::text, '') FROM registry.workflow_steps})->array->[0], qr/"page-editor"/, 'while the workflow is not there, the menu has the entry';
    $t->get_ok('/platform-dashboard')->status_is( 200, 'the home opens' )
        ->element_exists( '#shell-nav a[data-menu-entry="platform-tenants"]', 'with its menu' )->element_exists_not( 'a[href*="page-editor"]', 'and no link to the editor' );

    Registry::DAO::Workflow->from_yaml( $dao, $file );
    $t->get_ok('/platform-dashboard')->status_is(200)->element_exists( $entry, 'which is there after the import' );
};

done_testing;
