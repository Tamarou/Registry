#!/usr/bin/env perl
# ABOUTME: No preview of a page shows a real person, asks the database for one, or holds anything of another tenant.
# ABOUTME: It goes through the newest theme by its own lists: every page, every platform web component that a page may hold, every role.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use utf8;
use warnings;
use lib qw(lib t/lib);

use List::Util qw(uniq);
use Mojo::DOM;
use Mojo::Pg::Database;
use Mojolicious::Controller;
use Test::Mojo;
use Test::More;
use Test::Registry::Audiences;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( days_from_now import_all_workflows );
use Test::Registry::MadeTheme qw( component_class make_theme );
use Test::Registry::PageEditor qw(give_page_editor);
use Test::Registry::Sessions qw( book_child make_session session_offer );
use Test::Registry::SoloVersion qw(accept_solo);
use Registry::DAO::FamilyMember;
use Registry::DAO::Message;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::WaitlistEntry;
use Registry::DAO::WorkflowSteps::PageEditor;
use Registry::Theme;
use Registry::Theme::Help;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw( output failure_output todo_output );

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $audiences = Test::Registry::Audiences->new( db => $db, slug => 'clayhouse' );
give_page_editor( $dao, $audiences->tenant );
my %user  = map { $_->[0] =~ s/\Atenant //r => $_->[1] } $audiences->audiences;
my $other = Registry::DAO::Tenant->provision( $db, { name => 'Quillfold', slug => 'quillfold', users => [] } );
accept_solo( $db, $other );
my %in = map { $_ => $dao->connect_schema($_)->db } qw( clayhouse quillfold );

# A tenant's programs and families, each with words, an amount and a date that are nowhere else. $tag is in every name.
# Returns { public, private, ids, parents }: what anyone may see of it, what nobody may, the ids of its people and of what is
# theirs, and its parents.
my sub filled ( $slug, $tag, $cents ) {
    my $tenant_db = $in{$slug};
    my $user      = sub ( $name, $type ) {
        my $person = Registry::DAO::User->create( $db, { username => lc "$tag$name", name => "$name $tag", email => lc "$name\@$tag.example.com", user_type => $type } );
        Registry::DAO::Tenant->find( $db, { slug => $slug } )->add_user( $db, $person, 0, $type );
        $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $slug, $person->id );
        return $person;
    };
    my $teacher = $user->( Instructor => 'staff' );
    my $program = Test::Registry::Fixtures::create_project( $tenant_db,
        { status => 'published', name => "Program $tag", slug => lc "program-$tag", notes => "Notes $tag", program_type_slug => 'summer-camp' } );
    my $place = Test::Registry::Fixtures::create_location( $tenant_db, { name => "Place $tag", slug => lc "place-$tag", time_zone => 'America/New_York' } );
    my @weeks = map {
        scalar make_session( $tenant_db, project_id => $program->id, location_id => $place->id, teacher_id => $teacher->id, name => "Week$_ $tag", capacity => 9,
            waitlist => { kind => 'queue', offer_hold_hours => 24 }, days => [ map { days_from_now($_) } 10 * $_ .. 10 * $_ + 2 ] )
    } 1, 2;
    my @offers = map { session_offer( $tenant_db, $_, price_cents => $cents ) } @weeks;
    my ( @private, @ids, @parents );
    for my $number ( 1 .. 3 ) {
        my $parent  = $user->( "Parent$number" => 'parent' );
        my $student = $user->( "Student$number" => 'student' );
        my $born    = "19${number}7-0$number-19";
        my $child   = Registry::DAO::FamilyMember->create( $tenant_db, { family_id => $parent->id, child_name => "Child$number $tag", birth_date => $born, grade => "Grade$number$tag",
            medical_info => { allergies => ["Allergy$number$tag"] }, emergency_contact => { name => "Aunt$number $tag", phone => "555-01$number$number", relationship => 'Aunt' } } );
        my $booking = book_child( $tenant_db, $weeks[0], $offers[0], $parent->id, $child->id );
        my $waiting = Registry::DAO::WaitlistEntry->join( $tenant_db, { resource_id => $weeks[1]->id, family_member_id => $child->id, payer_user_id => $parent->id } );
        $tenant_db->query( 'INSERT INTO user_profiles (user_id, email, name, phone) VALUES (?, ?, ?, ?) ON CONFLICT (user_id) DO UPDATE SET phone = excluded.phone',
            $parent->id, $parent->email, $parent->name, "555-02$number$number" );
        my $payment = $tenant_db->query( 'INSERT INTO payments (user_id, amount_cents, status, metadata, completed_at) VALUES (?, ?, ?, ?, ?) RETURNING id',
            $parent->id, "76${number}431", 'completed', qq({"address":"$number Street $tag"}), "2001-0$number-23T00:00:00Z" )->array->[0];
        my $message = Registry::DAO::Message->send_message( $tenant_db,
            { sender_id => $teacher->id, subject => "Subject$number $tag", body => "Body$number $tag", message_type => 'update', scope => 'tenant-wide' }, [ $parent->id, $student->id ], send_now => 1 );
        push @private, ( map { "$_$number $tag" } qw( Parent Student Child Aunt Street Subject Body ) ), "Grade$number$tag", "Allergy$number$tag", "555-01$number$number", "555-02$number$number",
            "76${number}4.31", "7,6${number}4.31", "76${number}431", $born, "2001-0$number-23", lc("parent$number\@$tag"), lc("student$number\@$tag"), lc("${tag}parent$number"), lc "${tag}student$number";
        push @parents, $parent;
        push @ids, $payment, map { $_->id } $parent, $student, $child, $booking, $waiting, $message;
    }
    return {
        public  => [ "Program $tag", "Notes $tag", "Place $tag", "Week1 $tag", sprintf '$%d', $cents / 100 ],
        private => [ @private, "Instructor $tag", lc "instructor\@$tag" ],
        ids     => [ @ids, $teacher->id ],
        parents => \@parents,
    };
}
my $ours   = filled( clayhouse => 'Zyxxgrove', 43_200 );
my $theirs = filled( quillfold => 'Vexxmoor',  56_700 );

# The people of the tenant who signed in, the admin who asks among them, are as real.
my @members = @user{qw( admin staff parent student )};
push $ours->{private}->@*, map { ( $_->name, $_->username, $_->email ) } @members;
push $ours->{ids}->@*,     map { $_->id } @members;

my $app = Test::Mojo->new('Registry')->app;
my %planted;
{
    my $routes = $app->routes;
    my $before = $routes->children->@*;
    $routes->get('/sign-in-probe/:id')->to( cb => sub ($c) {
        $c->session( user_id => $c->stash('id') );
        $c->render( text => 'signed in' );
    } );
    $routes->get('/example-probe/*name')->to( cb => sub ($c) {
        my $name = $c->stash('name');
        $c->stash->{'registry.pages'}{$name} = { $c->page_for($name)->%*, is_example => 1 };
        $c->render( handler => 'page', template => $name, action => '/sent' );
    } );
    unshift $routes->children->@*, splice $routes->children->@*, $before;    # ahead of the /:workflow catch-alls
}
my sub signed_in ($person) {
    my $t = Test::Mojo->new($app);
    $t->ua->on( start => sub ( $, $tx ) { $tx->req->headers->host('clayhouse.localhost') } );
    return $t->get_ok( '/sign-in-probe/' . $person->id )->content_is('signed in');
}
my $t = signed_in( $user{admin} );
my $token = $t->get_ok('/auth/login')->tx->res->dom->at('input[name=csrf_token]')->{value};

# Runs $code and gives every value that was bound to a query meanwhile.
my $query = Mojo::Pg::Database->can('query');
my sub bound_in ($code) {
    my @bound;
    no warnings 'redefine';
    local *Mojo::Pg::Database::query = sub ( $self, $sql, @values ) { push @bound, map { ref eq 'HASH' ? values %$_ : ref eq 'ARRAY' ? @$_ : $_ } @values; return $self->$query( $sql, @values ) };
    my @result = $code->();
    return ( \@bound, @result );
}
my sub names_in ( $html, $words ) { return [ grep { index( lc $html, lc $_ ) >= 0 } @$words ] }
my sub ids_in ( $bound, $ids ) { my %is_real = map { $_ => 1 } @$ids; return [ uniq grep { defined && $is_real{$_} } @$bound ] }

# The preview of this text: its HTML, and what was asked of the database for it while the request was the made-up person's.
# That is while the page is rendered to a string, with all that it includes.
my $render = Mojolicious::Controller->can('render_to_string');
my sub preview ( $page, $role, $source ) {
    my @bound;
    our $is_inside;
    no warnings 'redefine';
    local *Mojolicious::Controller::render_to_string = sub (@args) {
        return $render->(@args) if $is_inside;
        local $is_inside = 1;
        my ( $bound, $html ) = bound_in( sub { return scalar $render->(@args) } );
        push @bound, @$bound;
        return $html;
    };
    $t->post_ok( '/page-editor/preview' => { Origin => 'http://clayhouse.localhost' } => form => { csrf_token => $token, page => $page, as => $role, source => $source } )->status_is(200);
    return ( $t->tx->res->text, \@bound );
}

my $theme = Registry::Theme->version( Registry::Theme->newest );
my $pages = Registry::DAO::WorkflowSteps::PageEditor->pages_of( $in{clayhouse}, $theme );
is_deeply [ sort map { $_->{page} } @$pages ], $theme->page_names, 'the tenant has every page of the theme';

# Each page as it ships, and with each component that it may hold put into it.
my @texts = map {
    my $page = $_;
    my $source = $theme->source( $page->{page} );
    map { { page => $page, what => $_->[0], source => $_->[1] } } [ 'as it ships' => $source ],
        map { [ "with $_->{name}" => "$source\n\n$_->{example}\n" ] } Registry::Theme::Help->of( $theme, $page->{page} )->{components}->@*;
} @$pages;

my @seen;    # { what, html, bound } of each preview
for my $text (@texts) {
    for my $role ( $text->{page}{seen_by}->@* ) {
        my ( $html, $bound ) = preview( $text->{page}{page}, $role, $text->{source} );
        push @seen, { what => "$text->{page}{page} $text->{what}, as $role", html => $html, bound => $bound };
        ok !$t->tx->res->dom->at('.page-errors'), "$seen[-1]{what} is shown";
    }
}
cmp_ok scalar @seen, '>=', 5 * 3 + 2, 'each page was seen by each role that can open it, as it ships and with each component';

subtest 'no name or address or amount of a real person is shown' => sub {
    cmp_ok scalar $ours->{private}->@*, '>', 60, 'there is much to find';
    is_deeply names_in( $_->{html}, $ours->{private} ), [], $_->{what} for @seen;
    my ($front) = grep { $_->{what} =~ /program-listing as it ships, as visitor/ } @seen;
    is_deeply names_in( $front->{html}, $ours->{public} ), $ours->{public}, 'while the programs, places and prices are the real ones';

    # The real pages of these people do show them, so the names are the right ones.
    my $real = signed_in( $ours->{parents}[0] )->get_ok('/parent/dashboard/bookings')->status_is(200);
    is_deeply names_in( $real->tx->res->text, $ours->{private} ), ['Child1 Zyxxgrove'], 'a real parent sees their child in a panel';
};

subtest 'no request of the made-up person asks for a real one' => sub {
    is_deeply ids_in( $_->{bound}, $ours->{ids} ), [], $_->{what} for @seen;
    cmp_ok scalar( map { $_->{bound}->@* } @seen ), '>', 50, 'much was asked';
    my @own = uniq grep { defined && /\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/ } map { $_->{bound}->@* } grep { $_->{what} =~ /as parent/ } @seen;
    cmp_ok scalar @own, '>=', 1, 'also for the person who was made up';
};

subtest 'nothing says Loading' => sub {
    for my $preview (@seen) {
        unlike $preview->{html}, qr/Loading/i, $preview->{what};
        is Mojo::DOM->new( $preview->{html} )->find('[hx-trigger*="load"], [data-home-panel][hx-get]')->size, 0, '... and nothing is asked for by itself';
    }
};

subtest 'nothing of another tenant is in a preview' => sub {
    my @all = ( $theirs->{private}->@*, $theirs->{public}->@*, 'Vexxmoor' );
    my @is_theirs = grep { !/\A[\d,.\$-]+\z/ || $_ eq '$567' } @all;    # the amounts and dates of the families are the same ones
    cmp_ok scalar @is_theirs, '>', 40, 'there is much to find';
    is_deeply names_in( $_->{html}, \@is_theirs ), [], $_->{what} for @seen;
    is_deeply ids_in( $_->{bound}, $theirs->{ids} ), [], "$_->{what} asks for nobody there" for @seen;

    # A page that names a place that only the other has.
    for my $role (qw( visitor parent student staff admin )) {
        my ($html) = preview( 'tenant-storefront/program-listing', $role, "``` program-list\nlocation place-vexxmoor\n```\n" );
        my $dom = $t->tx->res->dom;
        like $dom->at('.page-errors')->all_text, qr/There is no location called\s+place-vexxmoor/, "as $role: it is not there";
        $_->content('') for $dom->find('bdi, code')->each;    # what was typed is quoted
        is_deeply names_in( "$dom", \@is_theirs ), [], '... and nothing is said of it';
    }
};

# Were a real person shown by a component, or asked for, this test would find them.
subtest 'one real name in a component is found' => sub {
    my ( $id, $name ) = map { ( $_->id, $_->name ) } $ours->{parents}[1];
    $app->plugin( 'Registry::Plugin::Pages' => { theme => Registry::Theme->version( 1, make_theme(
        { 'pages/made/page.md' => "# Made\n\n``` made-note\n```\n", 'components/made-note.html.ep' => '<b><%= $name %></b>' },
        components => q{'MadeForTest::Leaks::Note'},
        general    => q{'made-note'},
        besides    => component_class( 'MadeForTest::Leaks::Note', roles => q{['admin']}, example => qq[\$_[0]->query( 'SELECT name FROM user_profiles WHERE user_id = ?', '$id' )->hash] ),
        contracts  => q[{ 'made/page' => { title => 'Made', layout => 'app' } }],
    ) ) } );
    my ($bound) = bound_in( sub { $t->get_ok('/example-probe/made/page')->status_is(200) } );
    ok grep( { $_ eq $name } names_in( $t->tx->res->text, $ours->{private} )->@* ), 'by the name';
    ok grep( { $_ eq $id } ids_in( $bound, $ours->{ids} )->@* ), 'and by the id';
};

done_testing;
