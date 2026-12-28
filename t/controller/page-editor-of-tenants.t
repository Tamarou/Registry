#!/usr/bin/env perl
# ABOUTME: How a tenant comes to the page editor and loses it: by signing up, by a deploy that moves it to the Solo that has it, by a plan that ends.
# ABOUTME: And that in a tenant only its own admin opens it, posts to it and asks for a preview, whatever is sent from elsewhere.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);

use App::Sqitch;
use Capture::Tiny qw(capture);
use Mojo::File qw(path);
use Mojo::JSON qw( encode_json to_json );
use Mojo::Pg;
use Mojo::URL;
use Test::More;
use Test::Registry::Audiences;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows platform_solo_offer_version_id );
use Test::Registry::Mojo;
use Test::Registry::OperatorRight qw(grant_in_schema);
use Test::Registry::Postgres;
use Test::Registry::SoloVersion qw(accept_solo);
use YAML::XS ();
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::ThemePage;
use Registry::DAO::ThemeSettings;
use Registry::DAO::User;
use Registry::DAO::Workflow;
use Registry::PageReader;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

# Signup's checkout step makes no Stripe call on Solo's $0 base.
delete @ENV{qw( STRIPE_PUBLISHABLE_KEY STRIPE_SECRET_KEY )};

# What a form of the editor asks for, and a word that it never has.
my @DO    = qw( save put-back start-again use-shipped use-own no-such-word );
my $FRONT = 'tenant-storefront/program-listing';
my $MARK  = 'xyzzy';    # in every text here. No token holds it, because tokens are hexadecimal.
my sub front ($words) { return "# $MARK $words\n\n``` program-list\n```\n" }

# A signed-in client for $user, or a visitor's, which follows no redirect.
my sub client ( $user = undef ) {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    authenticate_as( $t, $user ) if $user;
    return $t;
}
my sub admin_of ( $db, $tenant ) {
    my $slug  = $tenant->slug;
    my $admin = Registry::DAO::User->create( $db, { username => "${slug}_admin", name => 'An Admin', user_type => 'admin', email => "admin\@$slug.test" } );
    $tenant->add_user( $db, $admin, 0, 'admin' );
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $slug, $admin->id );
    return $admin;
}
my sub words_of ($node) { return $node ? $node->all_text =~ s/\s+/ /gr =~ s/\A | \z//gr : undef }

# The addresses in the menu of the page that $t has.
my sub menu_in ($t) { return $t->tx->res->dom->find('#shell-nav a[data-menu-entry]')->map( attr => 'href' )->to_array }

# What is stored of the pages of these schemas.
my sub stored ( $db, @schemas ) {
    return { map { my $table = $_; $table => $db->query("SELECT to_jsonb(x)::text FROM $table x ORDER BY 1")->arrays->flatten->to_array }
            map { ( "$_.theme_pages", "$_.theme_settings" ) } @schemas };
}

# The tenant $slug has the editor: its admin finds Pages in the menu of their home, last, and the page is there.
my sub has_editor_ok ( $db, $slug, $admin ) {
    my $copy = $db->query("SELECT authored_by, disabled_at IS NULL AS is_on FROM $slug.workflows WHERE slug = 'page-editor'")->hash;
    is_deeply $copy, { authored_by => 'registry', is_on => 1 }, "$slug has a copy of the workflow, which says that it is Registry's";
    my $t = client($admin);
    $t->get_ok( '/admin-dashboard' => { Host => "$slug.localhost" } )->status_is( 200, "the home of $slug" );
    is menu_in($t)->[-1], '/page-editor', '... has the entry in its menu, last';
    is words_of( $t->tx->res->dom->at('#shell-nav a[href="/page-editor"]') ), 'Pages', '... called Pages';
    $t->get_ok( '/page-editor' => { Host => "$slug.localhost" } )->status_is( 200, '... and the page is there' )->element_exists('[data-page-editor=list]')
        ->element_exists( qq{[data-page="$FRONT"]}, '... with the front page to edit' );
    return $t;
}

subtest 'a tenant that signs up gets the editor' => sub {
    my $run = $dao->find( Workflow => { slug => 'tenant-signup' } )->new_run($db);
    for my $answer ( {}, { slug => 'signed_up', name => 'Signed Up' }, { admin_username => 'signed_up_owner', admin_name => 'An Owner', admin_email => 'owner@signed-up.test' },
        { terms_accepted => 1, offer_version => platform_solo_offer_version_id($dao) } ) {
        $run->process( $db, $run->next_step($db), $answer );
    }
    my $tenant = Registry::DAO::Tenant->find( $db, { slug => 'signed_up' } );
    ok $tenant, 'the steps of the signup made a tenant';
    has_editor_ok( $db, 'signed_up', $tenant->primary_user($db) );
};

# ---- A database from before Solo had the editor, which a deploy then changes ----

my $CHANGE = 'solo-grants-page-editor';
my $old_pg = test_postgresql() or BAIL_OUT $Test::PostgreSQL::errstr;
my $old_dao;

# As the release before left it: two tenants on the Solo of then, of which one changed its menu, and in registry and
# both the workflows that this looks at. Written as rows, because the schema is older than the code here.
{
    my sub deploy (@to) {
        my ( $out, $err, $ok ) = capture { eval { App::Sqitch->new->run( 'sqitch', 'deploy', '-t', $old_pg->uri, @to ); 1 } };
        ok $ok, "deployed @to" or diag "$out$err";
        return;
    }
    deploy( '--to', "$CHANGE^" );
    my $before = Mojo::Pg->new( $old_pg->uri );
    my $bdb    = $before->db;
    for my $file (qw( admin-dashboard.yml user-creation.yml tenant-storefront.yaml page-editor.yaml )) {
        my $flow = YAML::XS::Load( path( workflows => $file )->slurp );
        my $id   = $bdb->query( q{INSERT INTO registry.workflows (slug, name, description, first_step, roles, public, authored_by) VALUES (?, ?, ?, ?, ?, ?, 'registry') RETURNING id},
            @$flow{qw( slug name description )}, $flow->{steps}[0]{slug}, $flow->{roles}, $flow->{public} ? 1 : 0 )->array->[0];
        my $last;
        for my $step ( $flow->{steps}->@* ) {
            my $metadata = $step->{metadata} && { $step->{metadata}->%* };
            $metadata->{menu} = [ grep { $_->{slug} ne 'page-editor' } $metadata->{menu}->@* ] if $metadata && $metadata->{menu};
            $last = $bdb->query( q{INSERT INTO registry.workflow_steps (workflow_id, slug, description, label, class, metadata, depends_on) VALUES (?, ?, ?, ?, ?, ?::jsonb, ?) RETURNING id},
                $id, @$step{qw( slug description label )}, $step->{class} // 'Registry::DAO::WorkflowStep', $metadata && to_json($metadata), $last )->array->[0];
        }
    }
    for my $slug (qw( held_old own_menu )) {
        my $id = $bdb->query( 'INSERT INTO registry.tenants (name, slug) VALUES ($1, $1) RETURNING id', $slug )->array->[0];
        $bdb->query( 'SELECT registry.clone_schema(?)', $slug );
        $bdb->query( q{INSERT INTO registry.entitlements (holder_tenant_id, offer_version_id, payment_plan_id, in_effect, terms_version)
                       SELECT ?, id, 'revenue_share', tstzrange(now() - interval '1 day', NULL, '[)'), '2026-11-01' FROM registry.offer_versions
                        WHERE offer_id = '00000000-0000-0000-0002-000000000001' AND published_at IS NOT NULL AND superseded_at IS NULL}, $id );
        $bdb->query( q{SELECT registry.copy_workflow(dest_schema => ?, workflow_id => id) FROM registry.workflows WHERE slug <> 'page-editor'}, $slug );
    }
    $bdb->query( q{UPDATE own_menu.workflow_steps SET metadata = jsonb_set(metadata, '{menu}', '[{"slug": "user-creation", "label": "Our people"}]') WHERE slug = 'dashboard-overview'} );
    $bdb->disconnect;

    # And all that comes after it, as a deploy runs them.
    deploy();
    $old_dao = Registry::DAO->new( url => $old_pg->uri );
}
my $old_db  = $old_dao->db;
my %old_admin = map { $_ => admin_of( $old_db, Registry::DAO::Tenant->find( $old_db, { slug => $_ } ) ) } qw( held_old own_menu );

subtest 'no dead entry before the copy is there' => sub {
    local $ENV{DB_URL} = $old_pg->uri;
    ok +Registry::DAO::Tenant->holds( $old_db, Registry::DAO::Tenant->find( $old_db, { slug => 'held_old' } )->id, 'run:page-editor' ), 'the tenant holds the right since the deploy';
    is $old_db->query(q{SELECT count(*) FROM held_old.workflow_steps WHERE metadata -> 'menu' @> '[{"slug": "page-editor"}]'})->array->[0], 1, 'and the entry is in its menu';
    is $old_db->query(q{SELECT count(*) FROM held_old.workflows WHERE slug = 'page-editor'})->array->[0], 0, 'but not yet the workflow';

    # A release imports and sweeps when it starts. This one does not, so what is seen here is what is there until then.
    my $t = Test::Registry::Mojo->new('Registry');
    $t->app->plugins->unsubscribe('before_server_start');
    authenticate_as( $t, $old_admin{held_old} );
    $t->get_ok( '/admin-dashboard' => { Host => 'held_old.localhost' } )->status_is( 200, 'the home answers' )->element_exists_not( 'a[href*="page-editor"]', 'without a link to the editor' );
    is_deeply menu_in($t), ['/user-creation'], '... and with one to what the tenant has';

    # What a release does when it starts, and then every few minutes.
    is_deeply +Registry::DAO::Tenant->reconcile_granted_workflows($old_db)->{failed}, [], 'the sweep runs';
    $t->get_ok( '/admin-dashboard' => { Host => 'held_old.localhost' } )->status_is(200);
    is menu_in($t)->[-1], '/page-editor', 'then the link is there';
    $t->get_ok( '/page-editor' => { Host => 'held_old.localhost' } )->status_is( 200, 'and leads to the editor' );
};

subtest 'a tenant that held the old Solo gets it' => sub {
    local $ENV{DB_URL} = $old_pg->uri;
    my $files = path('workflows')->list->grep(qr/\.ya?ml\z/)->to_array;
    $old_dao->import_workflows($files);
    Registry::DAO::Tenant->reconcile_granted_workflows($old_db);
    has_editor_ok( $old_db, 'held_old', $old_admin{held_old} );
};

subtest 'a kept menu does not keep the admin out' => sub {
    local $ENV{DB_URL} = $old_pg->uri;
    my %HOST = ( Host => 'own_menu.localhost' );
    my $t    = client( $old_admin{own_menu} );
    $t->get_ok( '/page-editor' => \%HOST )->status_is( 200, 'the editor opens at its address' )->element_exists(qq{[data-page="$FRONT"]});

    my $in = $old_dao->connect_schema('own_menu')->db;
    $t->get_ok( '/admin-dashboard' => \%HOST )->status_is(200)->element_exists_not( '#pages-needing-attention', 'the home tells of no problem' );
    Registry::DAO::ThemeSettings->save( $in, { version => 1, is_own => 1 } );
    $in->insert( 'theme_pages', { page => $FRONT, source => "# $MARK\n\n``` program-list\nlocation no-such-hall\n```\n", base_version => 1, saved_by => $old_admin{own_menu}->id } );
    $t->get_ok( '/admin-dashboard' => \%HOST )->status_is(200);
    like words_of( $t->tx->res->dom->at('#pages-needing-attention') ), qr/has a problem/, 'a page that has one is told of there';
    my $link = $t->tx->res->dom->at('#pages-needing-attention a')->{href};
    $t->get_ok( $link => \%HOST )->status_is( 200, 'with a link that leads to it' )->element_exists('[data-page-editor=edit]');

    $t->get_ok( '/admin-dashboard' => \%HOST )->status_is(200);
    is_deeply $t->tx->res->dom->find('#shell-nav a[data-menu-entry]')->map( \&words_of )->to_array, ['Our people'], 'and the menu is as the tenant made it';
};

# ---- Who gets in, in a tenant on Solo ----

my $audiences = Test::Registry::Audiences->new( db => $db, slug => 'clayhouse' );
my $tenant    = $audiences->tenant;
my %user      = map { $_->[0] => $_->[1] } $audiences->audiences;
my $other     = Registry::DAO::Tenant->provision( $db, { name => 'Kilnyard', slug => 'kilnyard', users => [] } );
accept_solo( $db, $other );
$user{"another tenant's admin"} = admin_of( $db, $other );
my %in = map { $_ => $dao->connect_schema($_)->db } qw( clayhouse kilnyard );

my $AT_HOME  = { Host => $audiences->tenant_host };
my $admin    = $audiences->client('tenant admin');
my %kept_out = (
    ( map { $_ => $audiences->client($_) } 'tenant staff', 'tenant parent', 'tenant student', 'visitor, tenant' ),
    "another tenant's admin"          => client( $user{"another tenant's admin"} ),
    'an operator who is no member' => $audiences->client('platform admin'),
);

# Each schema has an earlier version and a newer one, which visitors see.
my %version;
for my $slug ( sort keys %in ) {
    Registry::DAO::ThemeSettings->save( $in{$slug}, { version => 1, is_own => 1 } );
    my $by = $slug eq 'clayhouse' ? $user{'tenant admin'} : $user{"another tenant's admin"};
    for ( [ earlier => '2 days' ], [ newest => '1 day' ] ) {
        my ( $which, $ago ) = @$_;
        $version{$slug}{$which} = $in{$slug}->query( 'INSERT INTO theme_pages (page, source, base_version, saved_by, saved_at) VALUES (?, ?, 1, ?, now() - ?::interval) RETURNING id',
            $FRONT, front("$which in $slug"), $by->id, $ago )->array->[0];
    }
}

# For each word of a form, one that does what it says, sent to the tenant $slug as it is now.
my sub form ( $do, $slug = 'clayhouse', %but ) {
    return { do => $do, page => $FRONT, source => front('sent'), make_own => 1, opened => $version{$slug}{newest}, revision => $version{$slug}{earlier}, %but };
}

# The address of the newest run of the editor in $slug.
my sub run_of ($slug) {
    return $in{$slug}->query(q{SELECT '/page-editor/' || r.id || '/pages' FROM workflow_runs r JOIN workflows w ON w.id = r.workflow_id WHERE w.slug = 'page-editor' ORDER BY r.created_at DESC LIMIT 1})->array->[0];
}
$admin->get_ok( '/page-editor' => $AT_HOME )->status_is(200);

# Whoever asks is refused as the person that they are, not for a bad token, and is told nothing of the pages.
my sub refused_ok ( $t, $who, $what ) {
    if ( $who =~ /visitor/ ) { $t->status_is( 302, "$who, $what: sent away" )->header_like( Location => qr{/auth/login\z}, '... to sign in' ) }
    else                     { $t->status_is( 403, "$who, $what: refused" )->element_exists( '[data-refusal]', '... as a person' ) }
    $t->content_unlike( qr/data-page-editor|\Q$MARK\E (?:sent|earlier)/, '... and sees nothing of the editor' );
    return;
}

subtest 'only its admin may open it and post to it' => sub {
    my $before = stored( $db, qw( clayhouse kilnyard registry ) );
    my sub nobody_gets_in ($how) {
        for my $who ( sort keys %kept_out ) {
            my $t = $kept_out{$who};
            refused_ok( $t->get_ok( $_ => $AT_HOME ), $who, "$how: $_" ) for '/page-editor', "/page-editor?page=$FRONT";
            my $run = run_of('clayhouse');    # their own, when the copy let them begin one
            refused_ok( $t->get_ok( $run => $AT_HOME ), $who, "$how: a run" );
            for my $do (@DO) {
                $t->get_ok( '/' => $AT_HOME )->status_is(200);    # it gives the token of their own session
                refused_ok( $t->post_ok( $run => $AT_HOME => form => form($do) ), $who, "$how: $do" );
            }
        }
        is_deeply stored( $db, qw( clayhouse kilnyard registry ) ), $before, "$how: nothing has changed";
        return;
    }
    nobody_gets_in('as it comes');

    # A tenant can change its copy. That lets nobody else edit, because the step asks too.
    $in{clayhouse}->query(q{UPDATE workflows SET roles = '{admin,staff,parent,student}' WHERE slug = 'page-editor'});
    nobody_gets_in('with every role let in by the copy');
    $in{clayhouse}->query(q{UPDATE workflows SET roles = '{admin}' WHERE slug = 'page-editor'});

    $admin->reset_session;
    $admin->get_ok( '/page-editor' => $AT_HOME )->status_is( 200, 'the admin gets in' );
    $admin->post_ok( run_of('clayhouse') => $AT_HOME => form => form('no-such-word') )->status_is( 200, 'and may post' )->element_exists('[data-page-editor=list]');
    is_deeply stored( $db, qw( clayhouse kilnyard registry ) ), $before, 'where a word that means nothing changes nothing';
};

subtest 'a link changes nothing' => sub {
    my $kept = [ values $version{clayhouse}->%* ];

    # use-own does something only while the original pages are shown, and the others while the tenant's own are.
    my sub set ($do) {
        $in{clayhouse}->query( 'DELETE FROM theme_pages WHERE id != ALL(?::uuid[])', $kept );
        Registry::DAO::ThemeSettings->save( $in{clayhouse}, { version => 1, is_own => $do eq 'use-own' ? 0 : 1 } );
        return stored( $db, 'clayhouse' );
    }

    # What a link began, and nobody waits for, has ended once a later reading for the same tenant has.
    my sub unchanged_ok ( $before, $what ) {
        Registry::PageReader->read_p( [ { version => 1, name => $FRONT, source => front('waits') } ], { tenant => 'clayhouse' } )->wait;
        is_deeply stored( $db, 'clayhouse' ), $before, "$what: the pages and the settings are as they were";
        return;
    }
    for my $do (@DO) {
        my $before = set($do);
        for my $verb (qw( get_ok head_ok )) {
            $admin->reset_session;
            my $query = form($do);
            $admin->$verb( Mojo::URL->new('/page-editor')->query($query) => $AT_HOME )->status_is(200);
            unchanged_ok( $before, "$do, $verb, without a run" );
            $admin->$verb( Mojo::URL->new($_)->query($query) => $AT_HOME )->status_is(200) for '/page-editor', run_of('clayhouse');
            unchanged_ok( $before, "$do, $verb, with one" );
        }
    }

    # The same fields do it when a form has them.
    for my $do ( grep { $_ ne 'no-such-word' } @DO ) {
        my $before = set($do);
        $admin->get_ok( '/page-editor' => $AT_HOME )->post_ok( run_of('clayhouse') => $AT_HOME => form => form($do) )->status_is(200);
        isnt encode_json( stored( $db, 'clayhouse' ) ), encode_json($before), "$do, by a form, changes something";
    }
    set('save');
};

subtest 'only its admin may ask for a preview' => sub {
    my $before  = stored( $db, qw( clayhouse kilnyard ) );
    my $headers = { %$AT_HOME, Origin => 'http://' . $audiences->tenant_host };
    my %fields  = ( page => $FRONT, as => 'visitor', source => front('sent') );

    # Again when the tenant's copy of the workflow lets others in.
    for my $roles ( '{admin,staff,parent,student}', '{admin}' ) {
        $in{clayhouse}->query( q{UPDATE workflows SET roles = ? WHERE slug = 'page-editor'}, $roles );
        for my $who ( sort keys %kept_out ) {
            my $t = $kept_out{$who};
            $t->get_ok( '/' => $AT_HOME )->post_ok( '/page-editor/preview' => $headers => form => {%fields} )->status_is( 403, "$who, with $roles" )->content_unlike( qr/\Q$MARK\E|program-list/, '... sees no page' );
            like words_of( $t->tx->res->dom->at('[role=alert]') ), $who =~ /visitor/ ? qr/\AYou were signed out\./ : qr/\AYou are not signed in as an admin of this site\./, '... and is told why';
        }
    }
    $admin->get_ok( '/page-editor' => $AT_HOME )->post_ok( '/page-editor/preview' => $headers => form => {%fields} )->status_is( 200, 'the admin' )->text_is( h1 => "$MARK sent", '... sees it' );
    is_deeply stored( $db, qw( clayhouse kilnyard ) ), $before, 'and nothing is stored';
};

subtest 'one tenant never edits another' => sub {

    # Somebody who may edit both, so that nothing but the tenant of the address keeps the two apart.
    my $both = $user{'tenant admin'};
    $other->add_user( $db, $both, 0, 'admin' );
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', 'kilnyard', $both->id );
    my $AT_OTHER = { Host => 'kilnyard.localhost' };
    my $t        = client($both);
    $t->get_ok( '/page-editor' => $AT_HOME )->status_is(200);
    $t->get_ok( '/page-editor' => $AT_OTHER )->status_is( 200, 'they may edit the other too' );
    my %run    = map { $_ => run_of($_) } qw( clayhouse kilnyard );
    my $before = stored( $db, qw( clayhouse kilnyard ) );
    my sub untouched_ok ($what) {
        is_deeply stored( $db, qw( clayhouse kilnyard ) ), $before, "$what: neither has changed";
        $t->content_unlike( qr/ in clayhouse/, '... and nothing of the one is shown at the other' );
        return;
    }
    for my $do (qw( save put-back start-again )) {
        $t->get_ok( '/page-editor' => $AT_OTHER );
        $t->post_ok( $run{kilnyard} => $AT_OTHER => form => form($do) )->status_is( 200, "$do, in the other's run" );
        untouched_ok("$do, in the other's run");
        $t->get_ok( '/page-editor' => $AT_OTHER );
        $t->post_ok( $run{clayhouse} => $AT_OTHER => form => form($do) );
        cmp_ok $t->tx->res->code, '>=', 400, "$do, in a run that is not there";
        cmp_ok $t->tx->res->code, '<',  500, '... is refused';
        untouched_ok("$do, in a run that is not there");
    }
    $t->get_ok( Mojo::URL->new('/page-editor')->query( page => $FRONT, view => 'history', revision => $version{clayhouse}{$_} ) => $AT_OTHER )->status_is( 404, "the $_ version of the one is not at the other" )
        for qw( earlier newest );
    untouched_ok('its history');

    # The same forms, with what the other has, do what they say.
    $t->get_ok( '/page-editor' => $AT_OTHER )->post_ok( $run{kilnyard} => $AT_OTHER => form => form( 'put-back', 'kilnyard' ) )->status_is(200);
    is $in{kilnyard}->query('SELECT source FROM theme_pages ORDER BY saved_at DESC LIMIT 1')->array->[0], front('earlier in kilnyard'), 'a form with its own version puts it back';
    is_deeply stored( $db, 'clayhouse' ), { $before->%{qw( clayhouse.theme_pages clayhouse.theme_settings )} }, 'and the one is as it was';
};

# What is so today. Whether it is right is open.
subtest 'a tenant whose plan ended has no editor' => sub {
    my $visitor = client();
    my $t       = client( $user{'tenant admin'} );
    my $before  = stored( $db, 'clayhouse' );
    my $run     = run_of('clayhouse');
    my sub sees_own_ok ($what) { $visitor->get_ok( '/' => $AT_HOME )->status_is(200)->text_is( h1 => "$MARK newest in clayhouse", $what ) }
    my sub no_editor_ok ($when) {
        for my $path ( '/', '/admin-dashboard' ) {
            $t->get_ok( $path => $AT_HOME )->element_exists_not( 'a[href*="page-editor"]', "$when: no entry at $path leads to the editor" );
        }
        $t->get_ok( $_ => $AT_HOME )->status_is( 403, "$when: $_ is refused" )->element_exists_not('[data-page-editor]') for '/page-editor', "/page-editor?page=$FRONT", $run;
        for my $do (@DO) {
            $t->get_ok( '/' => $AT_HOME )->post_ok( $run => $AT_HOME => form => form($do) )->status_is( 403, "$when: and so is $do" )->element_exists( '[data-refusal]', '... not for its token' );
        }
        $t->get_ok( '/' => $AT_HOME )->post_ok( '/page-editor/preview' => $AT_HOME => form => { page => $FRONT, as => 'visitor', source => front('sent') } )->status_is( 403, "$when: and a preview" );
        is_deeply stored( $db, 'clayhouse' ), $before, "$when: its pages are kept as they were";
        return;
    }
    sees_own_ok('visitors see the page of the tenant');

    # Solo has the right to the storefront too, so the whole site is gone with it.
    $db->query( q{UPDATE registry.entitlements SET state = 'refunded', ended_at = now(), ended_reason = 'refunded', in_effect = tstzrange(lower(in_effect), now())
                   WHERE holder_tenant_id = ? AND state = 'active'}, $tenant->id );
    Registry::DAO::Tenant->reconcile_granted_workflows($db);
    no_editor_ok('without a plan');
    $visitor->get_ok( '/' => $AT_HOME )->status_is(403)->text_is( h1 => 'Not included in your plan', 'visitors are shown no page at all' );

    # With a plan that has the storefront and the home, and not the editor, the tenant's own pages stay on show.
    grant_in_schema( $dao, 'registry', $tenant->id, "run:$_" ) for qw( tenant-storefront admin-dashboard );
    Registry::DAO::Tenant->reconcile_granted_workflows($db);
    no_editor_ok('with a plan that lacks it');
    $t->get_ok( '/admin-dashboard' => $AT_HOME )->status_is( 200, 'the home is there' );
    sees_own_ok('and visitors see the page of the tenant, which nobody there can change');
};

$old_db->disconnect;
undef $old_dao;

done_testing;
