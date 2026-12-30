#!/usr/bin/env perl
# ABOUTME: The page editor's list: each page by the name people use, the state it is in, who changed it, and where it is seen.
# ABOUTME: A page that has a problem is told of there and on the admin's home, with what visitors see meanwhile, which is compared with what they get.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);

use Test::More;
use Test::Registry::Audiences;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows );
use Test::Registry::MadeTheme qw(make_theme);
use Test::Registry::Mojo;
use Test::Registry::SoloVersion qw(accept_solo);
use Registry::DAO::Location;
use Registry::DAO::Tenant;
use Registry::DAO::ThemeSettings;
use Registry::DAO::User;
use Registry::DAO::WorkflowSteps::PageEditor;
use Registry::Theme;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $FRONT   = 'tenant-storefront/program-listing';
my $DETAILS = 'location-management/location-details';
# The pages of offer-withdrawal in the order of its steps, which every tenant here has: by name, and as nobody changed them.
my @TAKE_BACK = map {"Taking back an offer: $_"} 'the list', 'before the button', 'done';
my %TAKE_BACK = map { ( "offer-withdrawal/$_" => 'shipped' ) } qw( choose confirm complete );
my %SHIPPED = map { $_ => Registry::Theme->version(1)->source($_) } $FRONT, $DETAILS;

# Text to look for later. No token holds it, because tokens are hexadecimal.
my $WORDS = 'xyzzy our own words';

# A page that changed and has no mistake, a storefront with this list, and one that lacks what it must have.
my $CHANGED = $SHIPPED{$DETAILS} =~ s/\n\n/\n\n$WORDS\n\n/r;
my $LIST    = "``` program-list\n```\n";
my $OLD     = "``` program-list\nlocation old-hall\n```\n";
my $NO_FORM = "# $WORDS\n";
my sub storefront (@lists) { return join "\n", "# Classes\n", "$WORDS\n", @lists }

my $platform  = Registry::DAO::Tenant->platform($db);
my $audiences = Test::Registry::Audiences->new( db => $db, slug => 'clayhouse' );

# The other tenant has the editor too, and no location-management.
my $other       = Registry::DAO::Tenant->provision( $db, { name => 'Kilnyard', slug => 'kilnyard', users => [] } );
my $other_admin = Registry::DAO::User->create( $db, { username => 'kiln_admin', name => 'Kiln Admin', user_type => 'admin', email => 'admin@kilnyard.test' } );
accept_solo( $db, $other );
$other->add_user( $db, $other_admin, 0, 'admin' );
$db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', 'kilnyard', $other_admin->id );
my %in = ( registry => $db, map { $_ => $dao->connect_schema($_)->db } qw( clayhouse kilnyard ) );

my $other_client = Test::Registry::Mojo->new('Registry');
$other_client->ua->max_redirects(0);
authenticate_as( $other_client, $other_admin );

# The admin of each, by schema: [ client, host ].
my %admin = (
    registry  => [ $audiences->client('platform admin'), $audiences->platform_host ],
    clayhouse => [ $audiences->client('tenant admin'),   $audiences->tenant_host ],
    kilnyard  => [ $other_client,                        'kilnyard.localhost' ],
);
my $visitor = $audiences->client('visitor, tenant');
my $parent  = $audiences->client('tenant parent');
my $staff   = $audiences->client('tenant staff');
my %user    = map { $_->[0] => $_->[1] } $audiences->audiences;

# Only now, because an application that starts, which it does at its first request, gives a tenant back what its offer lists.
$visitor->get_ok( '/' => { Host => $audiences->tenant_host } );
$in{kilnyard}->query(q{DELETE FROM workflow_steps WHERE workflow_id = (SELECT id FROM workflows WHERE slug = 'location-management')});
$in{kilnyard}->query(q{DELETE FROM workflows WHERE slug = 'location-management'});

# What each application logs as an error, which is then not on stderr: only that a page cannot be shown is expected.
my @logged;
for my $app ( map { $_->app } $visitor, $parent, $staff, map { $_->[0] } values %admin ) {
    $app->log->unsubscribe('message');
    $app->log->on( message => sub ( $, $level, @lines ) { push @logged, "@lines" if $level =~ /\A(?:error|fatal)\z/ } );
}

my sub set_own ( $slug, $is_own ) { Registry::DAO::ThemeSettings->save( $in{$slug}, { version => 1, is_own => $is_own } ); return }

# A revision, put in without a check, as an older release may have left it.
my sub plant ( $slug, $page, $source, %but ) {
    $in{$slug}->insert( 'theme_pages', { page => $page, source => $source, base_version => 1, saved_by => $user{'tenant admin'}->id, %but } );
    return;
}
my sub place ( $slug, $short, $name ) { return Registry::DAO::Location->create( $in{$slug}, { name => $name, slug => $short, time_zone => 'America/New_York' } ) }
my sub start_again () {
    for my $slug ( keys %in ) {
        $in{$slug}->query('DELETE FROM theme_pages');
        $in{$slug}->query(q{DELETE FROM locations WHERE slug IN ('old-hall', 'new-hall')});
        set_own( $slug, 0 );
    }
    return;
}

# The entries of the list that the admin of $slug sees.
my sub list_at ($slug) {
    my ( $t, $host ) = $admin{$slug}->@*;
    $t->get_ok( '/page-editor' => { Host => $host } )->status_is(200);
    return $t->tx->res->dom->find('main [data-page]');
}
my sub entry_of ( $slug, $page ) { return list_at($slug)->first( sub { $_->{'data-page'} eq $page } ) }
my sub words_of ($dom) { return $dom->all_text =~ s/\s+/ /gr }
my sub titles_at ($slug) { return list_at($slug)->map( sub { $_->at('h2')->text } )->to_array }
my sub states_at ($slug) { return { list_at($slug)->map( sub { ( $_->{'data-page'} => $_->{'data-state'} ) } )->each } }

# What a visitor gets at the tenant's front page.
my sub visit () { return $visitor->get_ok( '/' => { Host => $audiences->tenant_host } )->status_is( 200, 'a visitor is answered' )->tx->res->dom }

# What $t's home at $host says of pages, or undef.
my sub home_says ( $t, $host, $address ) {
    $t->get_ok( $address => { Host => $host } )->status_is( 200, 'the home opens' );
    my $told = $t->tx->res->dom->at('#pages-needing-attention');
    return $told && words_of($told);
}
my sub admins_home () { return home_says( $admin{clayhouse}->@*, '/admin-dashboard' ) }

subtest 'the front page first and then the others' => sub {
    start_again();
    is_deeply titles_at('clayhouse'), [ 'Front page: programs', 'Adding or changing a location', @TAKE_BACK ], 'by the names that people use';
    is_deeply titles_at('kilnyard'), [ 'Front page: programs', @TAKE_BACK ], 'a tenant without location-management does not see its page';

    my $words = words_of( $admin{clayhouse}[0]->get_ok( '/page-editor' => { Host => $admin{clayhouse}[1] } )->tx->res->dom->at('main') );
    unlike $words, qr/$_/i, "no $_" for qw( storefront location-management location-details program-listing ), 'location management', 'browse available';

    # By a theme with more pages: the front page's workflow, then by the slug, and in the order of the steps.
    my @names = map {"location-management/$_"} qw( complete location-details select-contact list-or-create a-step-that-is-gone );
    my %where = make_theme( { map { ( "pages/$_.md" => "Made\n" ) } @names, $FRONT, 'admin-dashboard/made', 'no-such-workflow/made' },
        contracts => '{ ' . join( ', ', map {"'$_' => { title => 'Made', layout => 'app' }"} @names, $FRONT, 'admin-dashboard/made', 'no-such-workflow/made' ) . ' }' );
    my $made  = Registry::Theme->version( 1, %where );
    my $pages = Registry::DAO::WorkflowSteps::PageEditor->pages_of( $in{clayhouse}, $made );
    is_deeply [ map { $_->{page} } @$pages ],
        [ $FRONT, 'admin-dashboard/made', map {"location-management/$_"} qw( list-or-create location-details select-contact complete a-step-that-is-gone ) ],
        'the first is the front page, and a page without a workflow is not there';
};

subtest 'the state of each page' => sub {
    start_again();
    my sub others_ok ($what) { is_deeply states_at('kilnyard'), { $FRONT => 'shipped', %TAKE_BACK }, "$what: the other tenant's is not changed" }
    is_deeply states_at('clayhouse'), { $FRONT => 'shipped', $DETAILS => 'shipped', %TAKE_BACK }, 'without a revision';
    like words_of( entry_of( 'clayhouse', $FRONT ) ), qr/Not changed/, 'in words';

    plant( 'clayhouse', $DETAILS, $CHANGED );
    is states_at('clayhouse')->{$DETAILS}, 'kept', 'one that is changed, while the original pages are shown';
    like words_of( entry_of( 'clayhouse', $DETAILS ) ), qr/You have your own version\. Staff and admins see the original/, 'in words';
    others_ok('kept');

    set_own( $_, 1 ) for qw( clayhouse kilnyard );
    is_deeply states_at('clayhouse'), { $FRONT => 'shipped', $DETAILS => 'own', %TAKE_BACK }, 'and once their own are shown';
    like words_of( entry_of( 'clayhouse', $DETAILS ) ), qr/Changed by Tenant Admin, /, 'in words';
    others_ok('own');

    plant( 'clayhouse', $DETAILS, $NO_FORM );
    is states_at('clayhouse')->{$DETAILS}, 'attention', 'one that cannot be shown';
    like words_of( entry_of( 'clayhouse', $DETAILS ) ), qr/Has a problem/, 'in words';
    others_ok('attention');
    set_own( 'clayhouse', 0 );
    is states_at('clayhouse')->{$DETAILS}, 'kept', 'which is no problem while nobody would see it';
    set_own( 'clayhouse', 1 );

    plant( 'clayhouse', $DETAILS, $SHIPPED{$DETAILS} );
    is states_at('clayhouse')->{$DETAILS}, 'shipped', 'one with the shipped text is not changed';
    plant( 'clayhouse', $DETAILS, $SHIPPED{$DETAILS} =~ s/\n/\r\n/gr );
    is states_at('clayhouse')->{$DETAILS}, 'shipped', 'whatever ends its lines';
    plant( 'clayhouse', $FRONT, storefront($LIST), base_version => 2 );
    is states_at('clayhouse')->{$FRONT}, 'shipped', 'and one of another version is not looked at';

    # An admin may not know the name Registry, nor what it means that a page ships.
    plant( 'clayhouse', $FRONT, storefront($OLD) );
    plant( 'clayhouse', $DETAILS, $NO_FORM );
    for my $is_own ( 0, 1 ) {
        set_own( 'clayhouse', $is_own );
        list_at('clayhouse');
        unlike words_of( $admin{clayhouse}[0]->tx->res->dom->at('main') ), qr/registry|shipped|default|as it came/i, 'the words are those of an admin';
    }
};

subtest 'a page whose location is gone needs attention' => sub {
    start_again();
    set_own( 'clayhouse', 1 );
    my $place = place( 'clayhouse', 'old-hall', 'Old Hall' );
    plant( 'clayhouse', $FRONT, storefront( $OLD, $LIST ) );
    is states_at('clayhouse')->{$FRONT}, 'own', 'while it is there';
    is visit()->find('program-list')->size, 2, 'with both lists';

    $in{clayhouse}->update( 'locations', { name => 'Grand Hall' }, { id => $place->id } );
    is states_at('clayhouse')->{$FRONT}, 'own', 'once it has another name';
    is visit()->find('program-list')->size, 2, 'with both lists still';

    $in{clayhouse}->delete( 'locations', { id => $place->id } );
    my $entry = entry_of( 'clayhouse', $FRONT );
    is $entry->{'data-state'}, 'attention', 'once it is gone';
    like words_of($entry), qr/Has a problem Line 6, "location old-hall": There is no location called old-hall\./, 'with the line and what was typed';
    is visit()->find('program-list')->size, 1, 'the storefront goes on with the other list';

    plant( 'clayhouse', $FRONT, storefront( $OLD =~ s{old-hall}{<i>hall</i>}r, $LIST ) );
    $entry = entry_of( 'clayhouse', $FRONT );
    like words_of($entry), qr{"location <i>hall</i>": There is no location called <i>hall</i>}, 'marks in it are text';
    is $entry->find('i')->size, 0, 'and nothing else';
};

subtest 'a page that no longer keeps its contract needs attention' => sub {
    start_again();
    set_own( 'clayhouse', 1 );
    plant( 'clayhouse', $DETAILS, "# xyzzy <b>marks</b>\n\n``` form location \"Go\"\ntext-input town \"<i>Town</i>\"\n```\n" );
    my $entry = entry_of( 'clayhouse', $DETAILS );
    is $entry->{'data-state'}, 'attention', 'a row without what the page must have';
    like words_of($entry), qr/Line 1, "# xyzzy <b>marks<\/b>": \S/, 'the first error, with its line';
    is $entry->find('b, i')->size, 0, 'whose marks are text';

    plant( 'clayhouse', $FRONT, $NO_FORM );
    like words_of( entry_of( 'clayhouse', $FRONT ) ), qr/Has a problem Line \d+.*program-list/, 'nor may the storefront lack its list';
    my $page = visit();
    unlike words_of($page), qr/xyzzy/, 'people see the original';
    is $page->find('program-list')->size, 1, 'with its list';
};

subtest 'who changed it and when' => sub {
    start_again();
    set_own( 'clayhouse', 1 );
    my @at = ( saved_at => '2026-03-04 23:30:00-05' );
    plant( 'clayhouse', $DETAILS, $CHANGED, @at );
    my $entry = entry_of( 'clayhouse', $DETAILS );
    like words_of($entry), qr/Changed by Tenant Admin, March 05, 2026 at 04:30 AM UTC/, 'the name, and the time in UTC';
    is $entry->at('time')->{datetime}, '2026-03-05T04:30:00Z', 'which a program can read too';

    my $marked = q{<b>Ann</b> & "Co" <script>alert(1)</script>};
    $in{clayhouse}->update( 'user_profiles', { name => $marked }, { user_id => $user{'tenant admin'}->id } );
    $entry = entry_of( 'clayhouse', $DETAILS );
    like words_of($entry), qr/Changed by \Q$marked\E, /, 'a name full of marks is text';
    is $entry->find('b, script')->size, 0, 'and nothing else';
    $in{clayhouse}->update( 'user_profiles', { name => 'Tenant Admin' }, { user_id => $user{'tenant admin'}->id } );

    for ( [ 'nobody', '11111111-2222-4333-8444-555555555555' ], [ 'someone whom only the platform knows', $user{'platform admin'}->id ] ) {
        my ( $who, $id ) = @$_;
        $in{clayhouse}->query('DELETE FROM theme_pages');
        plant( 'clayhouse', $DETAILS, $CHANGED, @at, saved_by => $id );
        like words_of( entry_of( 'clayhouse', $DETAILS ) ), qr/Changed by someone who has left, March 05/, "saved by $who";
    }
};

subtest 'where a page can be seen' => sub {
    start_again();
    my %seen = (
        clayhouse => { $FRONT => '/', $DETAILS => '/location-management' },
        kilnyard  => { $FRONT => '/' },
        registry  => { $FRONT => '/tenant-storefront', $DETAILS => '/location-management' },
    );
    for my $slug ( sort keys %seen ) {
        $seen{$slug}{$_} = '/offer-withdrawal' for keys %TAKE_BACK;
        my ( $t, $host ) = $admin{$slug}->@*;
        for my $entry ( list_at($slug)->each ) {
            my $page = $entry->{'data-page'};
            my %link = map { $_->text => $_->{href} } $entry->find('a')->each;
            is_deeply \%link, { 'See it' => $seen{$slug}{$page}, Edit => "/page-editor?page=" . $page =~ s{/}{%2F}r }, "$slug, $page: its links";
            $t->get_ok( $_ => { Host => $host } )->status_is( 200, "$slug: $_" ) for sort values %link;
        }
    }

    # A workflow that is switched off is seen nowhere.
    $in{clayhouse}->query(q{UPDATE workflows SET disabled_at = now() WHERE slug = 'location-management'});
    is_deeply entry_of( 'clayhouse', $DETAILS )->find('a')->map('text')->to_array, ['Edit'], 'no link leads to a refusal';
    set_own( 'clayhouse', 1 );
    for ( [ $SHIPPED{$DETAILS}, '' ], [ $CHANGED, ' Your text is kept.' ], [ $NO_FORM, ' Your text is kept.' ] ) {
        my ( $source, $kept ) = @$_;
        plant( 'clayhouse', $DETAILS, $source );
        like words_of( entry_of( 'clayhouse', $DETAILS ) ), qr/ Nobody can open this page now, because your plan does not include it\.\Q$kept\E Edit/, 'why nobody can open it, and that a text of their own is kept';
    }
    $in{clayhouse}->query(q{UPDATE workflows SET disabled_at = NULL WHERE slug = 'location-management'});
};

subtest 'the platform is told that its front page is another' => sub {
    start_again();
    my $told = qr/Your front page is another page, which cannot be changed here yet\./;
    is_deeply titles_at('registry'), [ 'Adding or changing a location', @TAKE_BACK, 'Programs' ], 'the page is not called the front page';
    like words_of( entry_of( 'registry', $FRONT ) ), $told, 'and beside it is why';
    unlike words_of( entry_of( 'registry', $DETAILS ) ), $told, 'but not beside another';
    unlike words_of( entry_of( $_, $FRONT ) ), $told, "$_ is not told" for qw( clayhouse kilnyard );
};

subtest 'the home tells of a page that needs attention' => sub {
    start_again();
    my %home = ( clayhouse => [ $admin{clayhouse}->@*, '/admin-dashboard' ], registry => [ $admin{registry}->@*, '/platform-dashboard' ] );
    my %name = ( clayhouse => 'Front page: programs', registry => 'Programs' );
    for my $slug ( sort keys %home ) {
        set_own( $slug, 1 );
        plant( $slug, $FRONT, storefront($LIST) );
        is home_says( $home{$slug}->@* ), undef, "$slug: nothing while all is well";
        plant( $slug, $FRONT, storefront( $OLD, $LIST ) );
        like home_says( $home{$slug}->@* ), qr/\Q$name{$slug}\E has a problem\. Visitors see this page without that part\./, "$slug: it is told";
        is $home{$slug}[0]->tx->res->dom->find('#pages-needing-attention a')->map( attr => 'href' )->join(' '), '/page-editor?page=tenant-storefront%2Fprogram-listing', "$slug: with a link";
        $home{$slug}[0]->get_ok( '/page-editor?page=tenant-storefront%2Fprogram-listing' => { Host => $home{$slug}[1] } )->status_is(200);
    }
    plant( 'clayhouse', $DETAILS, $NO_FORM );
    admins_home();
    is $admin{clayhouse}[0]->tx->res->dom->find('#pages-needing-attention a')->size, 2, 'each has its own';
    is home_says( $staff, $audiences->tenant_host, '/admin-dashboard' ), undef, 'staff see nothing of it';

    $in{clayhouse}->query(q{UPDATE workflows SET disabled_at = now() WHERE slug = 'location-management'});
    like admins_home(), qr/location has a problem\. Nobody can open this page now, because your plan does not include it\. Your text is kept\./, 'nor is it said that visitors see a page that is switched off';
    $in{clayhouse}->query(q{UPDATE workflows SET disabled_at = NULL WHERE slug = 'location-management'});

    # The statements about pages that a home asks for, counted on the connection of the request.
    my @sql;
    my $app     = $admin{clayhouse}[0]->app;
    my $connect = $app->renderer->helpers->{dao};
    $app->helper( dao => sub (@args) {
        my $made = $connect->(@args);
        $made->db->dbh->{Callbacks} = { prepare_cached => sub { push @sql, $_[1] if defined $_[1]; return } };
        return $made;
    } );
    my sub asked_of_pages () { @sql = (); my $says = admins_home(); return ( $says, scalar grep {/theme_pages/} @sql ) }
    is_deeply [ map { !!$_ } asked_of_pages() ], [ !!1, !!1 ], 'the counter sees what is asked';
    set_own( 'clayhouse', 0 );
    is_deeply [ asked_of_pages() ], [ undef, 0 ], 'while the original pages are shown, nothing is asked and nothing told';
    ok scalar(@sql), 'though the home asked for other things';
    $app->helper( dao => $connect );
};

subtest 'a storefront whose only list is gone still answers' => sub {
    start_again();
    set_own( 'clayhouse', 1 );
    my $place = place( 'clayhouse', 'old-hall', 'Old Hall' );
    plant( 'clayhouse', $FRONT, storefront($OLD) );
    my $nobody = qr/Nobody can register on this page\./;
    is visit()->find('program-list')->size, 1, 'while the location is there, so is the list';
    unlike words_of( entry_of( 'clayhouse', $FRONT ) ), $nobody, 'and nobody is told';

    $in{clayhouse}->delete( 'locations', { id => $place->id } );
    my $before = @logged;
    my $page   = visit();
    is $page->find('program-list')->size, 0, 'once it is gone, the list is too';
    like words_of( $page->at('main') ), qr/Classes $WORDS/, 'and the words stay';
    is $page->find('header [data-brand], header a[href="/auth/login"]')->size, 2, 'with the header, and the way to sign in';
    $parent->get_ok( '/' => { Host => $audiences->tenant_host } )->status_is( 200, 'a parent is answered too' )
        ->element_exists( '#shell-nav a[data-menu-entry="session-checkout"]', 'and has the menu' )->element_exists_not('program-list');
    is scalar @logged, $before, 'and no error';
    like words_of( entry_of( 'clayhouse', $FRONT ) ), $nobody, 'the list of pages says so';
    like admins_home(), $nobody, 'and the home';

    for ( [ 'two lists that name it', 1, $OLD, $OLD ], [ 'a second list that is right', 0, $OLD, $LIST ], [ 'and before it', 0, $LIST, $OLD ] ) {
        my ( $what, $is_told, @lists ) = @$_;
        plant( 'clayhouse', $FRONT, storefront(@lists) );
        is !!( words_of( entry_of( 'clayhouse', $FRONT ) ) =~ $nobody ), !!$is_told, "$what, on the list";
        is !!( admins_home() =~ $nobody ), !!$is_told, "$what, on the home";
    }
    plant( 'clayhouse', $FRONT, $NO_FORM );
    unlike words_of( entry_of( 'clayhouse', $FRONT ) ), $nobody, 'nor is it said of a page that is not shown, whose original has its list';
    unlike admins_home(), $nobody, 'nor on the home';
};

subtest 'a page that needs attention says what people see' => sub {
    start_again();
    set_own( 'clayhouse', 1 );
    my %case = (
        'a record that is gone'        => [ storefront( $OLD, $LIST ), 'Visitors see this page without that part.', 1 ],
        'a page that cannot be shown' => [ $NO_FORM,                  'Visitors see the original page.',           0 ],
    );
    for my $what ( sort keys %case ) {
        my ( $source, $says, $is_seen ) = $case{$what}->@*;
        plant( 'clayhouse', $FRONT, $source );
        my $words = words_of( entry_of( 'clayhouse', $FRONT ) );
        like $words, qr/Line \d+.*\Q$says\E/, "$what: beside the error";
        is scalar( () = $words =~ /Visitors see/g ), 1, "$what: and nothing else";
        like admins_home(), qr/\Q$says\E/, "$what: on the home";
        my $page = visit();
        is !!( words_of($page) =~ /$WORDS/ ), !!$is_seen, "$what: which is what a visitor gets";
        is $page->find('program-list')->size, 1, "$what: with the list that is right";
    }
};

# Two processes serve while a deploy runs, so a page may get its first save between the step's look and the page's.
subtest 'a page saved for the first time meanwhile' => sub {
    start_again();
    set_own( 'clayhouse', 1 );
    plant( 'clayhouse', $DETAILS, $CHANGED );
    my ( $t, $host ) = $admin{clayhouse}->@*;
    my $looked = 0;
    my $hook = $t->app->hook( before_render => sub ( $c, $args ) {
        my $screen = $args->{screen} // $c->stash('screen') // return;
        $looked += grep { delete $_->{saved} } $screen->{pages}->@*;
    } );
    my $entry = entry_of( 'clayhouse', $DETAILS );
    $t->app->plugins->unsubscribe( before_render => $hook );
    ok $looked, 'the step had not seen it';
    like words_of($entry), qr/Changed just now/, 'the list opens and says so';
};

is_deeply [ grep { !/which cannot be shown, so the shipped one is/ } @logged ], [], 'nothing else was logged as an error';

done_testing;
