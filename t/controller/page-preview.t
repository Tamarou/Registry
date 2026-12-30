#!/usr/bin/env perl
# ABOUTME: The preview of a page before it is saved: what each kind of person would see, who may ask, and what its answer may do.
# ABOUTME: One application serves every browser here, so what a preview left behind would show in the next answer.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use utf8;
use warnings;
use lib qw(lib t/lib);

use CommonMark;
use Mojo::File;
use Mojo::JSON;
use Mojo::Pg::Database;
use Mojo::Promise;
use Mojo::URL;
use Test::Mojo;
use Test::More;
use Test::Registry::Audiences;
use Test::Registry::CpuTime qw(least_cpu_time);
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( days_from_now import_all_workflows );
use Test::Registry::ReadingChild qw(reading_child);
use Test::Registry::Sessions qw( make_session session_offer );
use Test::Registry::SoloVersion qw(accept_solo);
use Registry::DAO::Tenant;
use Registry::DAO::ThemeSettings;
use Registry::DAO::User;
use Registry::Middleware::RateLimit;
use Registry::PageReader;
use Registry::Theme;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw( output failure_output todo_output );

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $audiences = Test::Registry::Audiences->new( db => $db, slug => 'clayhouse' );
my $tenant    = $audiences->tenant;
my $in_tenant = $dao->connect_schema('clayhouse')->db;
my %user      = map { $_->[0] =~ s/\Atenant //r => $_->[1] } $audiences->audiences;

# Another tenant that has the editor, one that has not, and an operator who is a member of neither.
my %host = ( clayhouse => $audiences->tenant_host );
for my $slug (qw( kilnyard bareyard )) {
    my $other = Registry::DAO::Tenant->provision( $db, { name => "\u$slug", slug => $slug, users => [] } );
    accept_solo( $db, $other ) if $slug eq 'kilnyard';
    $user{"$slug admin"} = Registry::DAO::User->create( $db, { username => "${slug}_admin", name => "\u$slug Admin", user_type => 'admin', email => "admin\@$slug.test" } );
    $other->add_user( $db, $user{"$slug admin"}, 0, 'admin' );
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $slug, $user{"$slug admin"}->id );
    $host{$slug} = "$slug.localhost";
}

# A program with a place and a price.
my $program = Test::Registry::Fixtures::create_project( $in_tenant,
    { status => 'published', name => 'Real Chess Camp', slug => 'real-chess-camp', notes => 'Bring a hat', program_type_slug => 'summer-camp' } );
my $place = Test::Registry::Fixtures::create_location( $in_tenant, { name => 'Real Hall', slug => 'real-hall', time_zone => 'America/New_York' } );
my $week = make_session( $in_tenant, project_id => $program->id, location_id => $place->id, name => 'Real Week', capacity => 7,
    days => [ map { days_from_now($_) } 14 .. 16 ] );
session_offer( $in_tenant, $week, price_cents => 12300 );

my $app = Test::Mojo->new('Registry')->app;
{
    my $routes = $app->routes;
    my $before = $routes->children->@*;
    $routes->get('/sign-in-probe/#who')->to( cb => sub ($c) {
        $c->session( user_id => $user{ $c->stash('who') }->id );
        $c->render( text => 'signed in' );
    } );
    $routes->get('/offer-probe')->to( cb => sub ($c) { $c->session( offer_passkey => 1 ); $c->render( text => 'offered' ) } );
    $routes->get('/dies-probe')->to( cb => sub ($c) { die "as it should\n" } );
    unshift $routes->children->@*, splice $routes->children->@*, $before;    # ahead of the /:workflow catch-alls
}
my @logged;
$ENV{LOG_LEVEL} = 'trace';
$app->log->level('trace')->unsubscribe('message');
$app->log->on( message => sub ( $, $level, @lines ) { push @logged, "[$level] @lines" } );

my $FRONT   = 'tenant-storefront/program-listing';
my $DETAILS = 'location-management/location-details';
my $THEME   = Registry::Theme->version( Registry::Theme->newest );
my @ROLES   = qw( visitor parent student staff admin );
my $MARK    = 'xyzzy';    # in every text that is typed here. No token holds it, because tokens are hexadecimal.
my %TEXT    = ( $FRONT => "# $MARK words\n\n" . $THEME->source($FRONT), $DETAILS => $THEME->source($DETAILS) =~ s/\n\n/\n\n$MARK words\n\n/r );

my $KEPT       = 'Your text is still in the box. Press Save: nothing is saved, and you get your text to copy and a link to sign in.';
my $SIGNED_OUT = "You were signed out. $KEPT";
my $NO_ADMIN   = "You are not signed in as an admin of this site. $KEPT";

my $POLICY = q{default-src 'self'; script-src 'self' js.stripe.com; style-src 'self' 'unsafe-inline' fonts.googleapis.com; connect-src 'self' api.stripe.com; }
    . q{frame-src js.stripe.com; img-src 'self' data:; font-src 'self' fonts.googleapis.com fonts.gstatic.com; object-src 'none'; base-uri 'none'};

my sub browser ($who = undef, $slug = 'clayhouse' ) {
    my $t = Test::Mojo->new($app);
    $t->ua->max_redirects(0);
    $t->ua->on( start => sub ( $, $tx ) { $tx->req->headers->host( $host{$slug} ) } );
    $t->get_ok("/sign-in-probe/$who")->content_is('signed in') if defined $who;
    return $t;
}
my sub token ($t) { return $t->get_ok('/auth/login')->status_is(200)->tx->res->dom->at('input[name=csrf_token]')->{value} }

# What the browser of whoever opened the editor sends with Preview.
my sub form_of ( $t, %but ) {
    $t->{preview_token} //= token($t);
    my %fields = ( csrf_token => $t->{preview_token}, page => $FRONT, as => 'visitor', source => $TEXT{ $but{page} // $FRONT } // $TEXT{$FRONT}, opened => '', %but );
    delete @fields{ grep { !defined $fields{$_} } keys %fields };
    $fields{source} =~ s/\n/\r\n/g if defined $fields{source};
    return \%fields;
}
my sub headers ( $slug = 'clayhouse' ) { return { Origin => "http://$host{$slug}" } }
my sub preview ( $t, %but ) {
    my $headers = delete $but{headers} // headers();
    return $t->post_ok( '/page-editor/preview' => $headers => form => form_of( $t, %but ) );
}

# To the letter, what the answer in the frame may do.
my sub framed_ok ($t, $what) {
    $t->header_is( 'Content-Security-Policy' => "sandbox; $POLICY", "$what: the whole policy, and a sandbox" )
        ->header_is( 'X-Frame-Options' => 'SAMEORIGIN' )->header_is( 'Cache-Control' => 'no-store' )->header_is( 'X-Content-Type-Options' => 'nosniff' );
    return;
}
my sub as_usual_ok ( $t, $what ) {
    $t->header_is( 'Content-Security-Policy' => $POLICY, "$what: the usual policy" )->header_is( 'X-Frame-Options' => 'DENY' );
    return;
}

my sub words_of ($node) { return $node ? $node->all_text =~ s/\s+/ /gr =~ s/\A | \z//gr : '' }
my sub dom      ($t)    { return $t->tx->res->dom }
my sub said     ($t)    { return words_of( dom($t)->at('[role=alert]') ) }

# What a person finds in the bar: each entry of their menu, and which of them says that it is here.
my sub menu_in ($dom) { return [ map { ( $_->{'aria-current'} ? '*' : '' ) . words_of($_) } $dom->find('.shell-bar .shell-link, .shell-bar summary')->each ] }
my sub panels_in ($dom) { return $dom->find('[data-home-panel]')->map( sub { $_->{'data-home-panel'} } )->to_array }

# The counts of all tables that hold anything of the tenant's or of the platform's.
my sub counts () {
    return { map {
        my ( $schema, $table ) = @$_;
        ( "$schema.$table" => $db->query( 'SELECT count(*) FROM ' . $db->dbh->quote_identifier( $schema, $table ) )->array->[0] )
    } $db->query(q{SELECT table_schema, table_name FROM information_schema.tables WHERE table_schema IN ('registry', 'clayhouse') AND table_type = 'BASE TABLE'})->arrays->@* };
}

my $admin = browser('admin');

subtest 'the page as each kind of person sees it' => sub {
    for my $role (@ROLES) {
        my $theirs = browser( $role eq 'visitor' ? undef : $role )->get_ok('/')->status_is(200);
        preview( $admin, as => $role )->status_is(200)->content_type_is('text/html;charset=UTF-8');
        framed_ok( $admin, $role );
        my ( $real, $shown ) = map { dom($_) } $theirs, $admin;
        is_deeply menu_in($shown), menu_in($real), "$role: the menu is theirs";
        ok scalar menu_in($shown)->@*, '... and there is one';
        is_deeply panels_in($shown), panels_in($real), '... and so are the panels';
        is words_of( $shown->at('h1') ), "$MARK words", '... the unsaved words are in it';
        is $shown->at('title')->text, "$MARK words - Orphan Tenant", '... and in its title';
        is $shown->find('program-list')->size, 1, '... with the programs';
        unlike "$shown", qr/Tenant (?:Admin|Parent|Student|Staff)/, '... and nobody real is named';
    }
    is_deeply panels_in( dom( preview( $admin, as => 'parent' ) ) ), [qw( bookings upcoming_events recent_attendance waitlist messages )], 'a parent has five panels';
    is_deeply panels_in( dom( preview( $admin, as => 'visitor' ) ) ), [], 'and a visitor none';

    for my $role (qw( admin staff )) {
        my $theirs = browser($role)->get_ok('/location-management')->status_is(200);
        my $shown = dom( preview( $admin, page => $DETAILS, as => $role )->status_is(200) );
        is_deeply menu_in($shown), menu_in( dom($theirs) ), "the location form as $role: the menu is theirs, and marks where they are";
        like words_of( $shown->at('.page-content') ), qr/\A$MARK words/, '... the unsaved words are in it';
        is $shown->at('[name=name]')->{value}, 'Sample Hall', '... and an invented place';
        is $shown->find('[name=csrf_token], [name=_page_note]')->size, 0, '... with no token in its form';
        is $shown->at('body')->{'data-layout'}, 'workflow', '... in its own layout';
    }
    # What was remembered of the admin who asks, that they may open the editor, is not said of anybody else.
    my $metadata = q{UPDATE workflow_steps s SET metadata = %s FROM workflows w WHERE w.id = s.workflow_id AND w.slug = 'tenant-storefront' AND s.metadata ? 'menu'} =~ s/ \?/ \\?/r;
    $in_tenant->query( sprintf $metadata, q{jsonb_set( s.metadata, '{menu}', s.metadata -> 'menu' || '[{"slug":"page-editor","label":"Only an admin"}]' )} );
    my $menu = menu_in( dom( preview( $admin, as => 'parent' ) ) );
    ok @$menu > 1 && !grep( {/Only an admin/} @$menu ), 'a parent has no entry that only an admin may open';
    $in_tenant->query( sprintf $metadata, q{jsonb_set( s.metadata, '{menu}', ( s.metadata -> 'menu' ) - -1 )} );

    unlike join( "\n", @logged ), qr/$MARK|\[(?:warn|error|fatal)\]/, 'the log has nothing of the text, and no complaint';

    # Every list on a page has the same programs, which are read once.
    my $reads = 0;
    my $query = Mojo::Pg::Database->can('query');
    no warnings 'redefine';
    local *Mojo::Pg::Database::query = sub ( $self, $sql, @values ) { $reads++ if $sql =~ /p\.notes AS project_notes/; return $self->$query( $sql, @values ) };
    is dom( preview( $admin, source => "``` program-list\n```\n\n" x 20 ) )->find('program-list')->size, 20, 'as many lists as a page may have';
    is $reads, 1, 'and the programs are read once for all of them';
};

subtest 'only the roles that can open the page are offered' => sub {
    my sub offered ($page) {
        return $admin->get_ok( Mojo::URL->new('/page-editor')->query( page => $page ) )->status_is(200)->tx->res->dom->find('select[name=as] option')->map( sub { $_->{value} } )->to_array;
    }
    is_deeply offered($FRONT), \@ROLES, 'everyone can open the front page';
    my $dom = dom($admin);
    is_deeply [ map { $_->text } $dom->find('select[name=as] option')->each ], [ 'Visitor', 'Parent', 'Student', 'Staff member', 'Admin' ], 'by the words that people use';
    ok $dom->at('label[for=as]'), 'and the list has a label';
    is_deeply { $dom->at('button[formaction]')->%* }, { type => 'submit', class => 'btn btn-outline', formaction => '/page-editor/preview', formtarget => 'preview', formnovalidate => undef },
        'the button sends the form into the frame, and says nothing of a save';
    ok $dom->at("form[data-page-form] $_"), "$_ is in the form with the text" for 'textarea[name=source]', 'select[name=as]', 'button[formaction]', 'button[value=save].btn-primary';
    is_deeply $dom->find('main [type=submit]')->map('text')->to_array, [ 'Preview', 'Save' ], 'Preview comes first, so Enter in a field saves nothing';
    is_deeply { $dom->at('iframe')->%* }, { name => 'preview', title => 'Preview', sandbox => '', class => 'page-preview' }, 'the frame allows nothing';
    like words_of( $dom->at('section[aria-label=Preview]') ), qr/Preview Nobody else sees this yet\. The people in it are invented\. It is always shown in light colours\. It is narrower than the page, so menus may look as they do on a phone\.\z/, 'and what it shows is said beside it';

    is_deeply offered($DETAILS), [qw( staff admin )], 'only the staff and an admin can open the form of a location';
    for my $case ( map( { [ $DETAILS, $_ ] } qw( visitor parent student ) ), map { [ $FRONT, $_ ] } 'operator', '', 'Admin', 'everyone', 'x<b>' ) {
        my ( $page, $as ) = @$case;
        preview( $admin, page => $page, as => $as )->status_is(400);
        is said($admin), 'Nobody like that can open this page. Choose somebody else, and press Preview again.', "$page as '$as' is refused in words";
        framed_ok( $admin, 'and in the frame' );
        $admin->content_unlike(qr/$MARK/);
    }
    preview( $admin, as => undef )->status_is(400);
    for my $page ( 'no/page', 'layouts/app', '', undef ) {
        preview( $admin, page => $page )->status_is(404);
        like said($admin), qr/\AThis page is not here now, so there is no preview\./, 'and so is a page called ' . ( $page // 'nothing' );
        framed_ok( $admin, 'in the frame' );
    }
};

subtest 'a page with mistakes shows them in the frame' => sub {
    my sub mistakes () { return dom($admin)->find('.page-errors li')->map( \&words_of )->to_array }
    @logged = ();
    preview( $admin, source => "# $MARK {{no.such}}\n\n<b>&</b>\n\n``` program-list\n```\n" )->status_is(200);
    framed_ok( $admin, 'two mistakes' );
    is_deeply mistakes(), [
        qq{Line 1, "# $MARK {{no.such}}": This page has no value called {{no.such}}: take it out, or write the words themselves.},
        'Line 3, "<b>&</b>": A page cannot hold HTML: take it out, and write what you need in Markdown.',
    ], 'two mistakes, each with its line and how that starts';
    ok !dom($admin)->at('program-list, form, script'), 'and nothing of the page';

    preview( $admin, source => "``` program-list\nlocation real-hal\n```\n" )->status_is(200);
    is_deeply mistakes(), ['Line 2, "location real-hal": There is no location called real-hal. Did you mean real-hall?'], 'a location that is not there';

    # Two are read while this one waits, so that it is this process that says busy.
    my $answered;
    my @others = map { Registry::PageReader->read_p( [ { version => 1, name => $FRONT, source => '*a ' x 30_000 } ], { tenant => $_ } ) } ('clayhouse') x 4;
    my $asked = $admin->ua->post_p( '/page-editor/preview' => headers() => form => form_of($admin) )->then( sub ($tx) { $answered = $tx } );
    Mojo::Promise->all( $asked, @others )->wait;
    is words_of( $answered->res->dom->at('.page-errors li') ), 'We are busy just now. Nothing is saved. Try again in a moment.', 'busy';
    is $answered->res->headers->header('X-Frame-Options'), 'SAMEORIGIN', 'in the frame';

    # A reading that is stopped by the clock is too slow.
    my $child = reading_child();
    $asked = $admin->ua->inactivity_timeout(30)->post_p( '/page-editor/preview' => headers() => form => form_of( $admin, source => '*a ' x 30_000 ) )->then( sub ($tx) { $answered = $tx } );
    Mojo::Promise->all( $asked, $child->then( sub ($pid) { kill STOP => $pid } ) )->wait;
    like words_of( $answered->res->dom->at('.page-errors li') ), qr/\AThis page takes too long to read\. Make it shorter/, 'too slow';

    # One that dies is no mistake of the page.
    @logged = ();
    $child  = reading_child();
    $asked  = $admin->ua->post_p( '/page-editor/preview' => headers() => form => form_of( $admin, source => "$MARK " . '*a ' x 30_000 ) )->then( sub ($tx) { $answered = $tx } );
    Mojo::Promise->all( $asked, $child->then( sub ($pid) { kill KILL => $pid } ) )->wait;
    is $answered->res->code, 500, 'a reading that dies';
    is words_of( $answered->res->dom->at('[role=alert]') ), 'Something went wrong, so there is no preview. Try again.', 'is told in words';
    is $answered->res->headers->header('X-Frame-Options'), 'SAMEORIGIN', 'in the frame';
    is scalar( grep {/\[error\] The page \Q$FRONT\E was not previewed: /} @logged ), 1, 'and in the log';
    unlike join( "\n", @logged ), qr/$MARK/, 'without the text';

    # A long text goes nowhere.
    for my $case ( [ 'over a page' => 102_401 ], [ 'over what is shown again' => 500_001 ], [ 'a million' => 1_000_000 ] ) {
        my ( $what, $length ) = @$case;
        preview( $admin, source => $MARK . 'a' x ( $length - 5 ) )->status_is(200);
        is_deeply mistakes(), ['This page is too long to read: shorten it to 102,400 characters or fewer.'], "$what: it is too long";
        cmp_ok length $admin->tx->res->body, '<', 5_000, '... and is not sent back';
    }
    {
        local $ENV{MOJO_MAX_MESSAGE_SIZE};
        my $before = $app->max_request_size;
        $app->max_request_size(50_000);
        preview( $admin, source => "$MARK " . 'a' x 90_000 );
        $app->max_request_size($before);
        $admin->status_is(413);
        is said($admin), 'What you sent is too long to show here. Make it shorter.', 'a request that was cut is told so';
        framed_ok( $admin, 'in the frame' );
    }
    preview($admin)->status_is(200)->text_is( h1 => "$MARK words" );
};

subtest 'text that may show otherwise has a hint above the page' => sub {
    preview( $admin, source => "\x{2022} $MARK\n\x{2022} <b\n\n$TEXT{$FRONT}" )->status_is(200);
    is_deeply dom($admin)->find('body > [data-hints]:first-child li')->map( \&words_of )->to_array,
        [qq{Lines 1 to 2, "\x{2022} $MARK": These lines begin with \x{2022}. Begin each with - and a space to make a list.}], 'with its lines';
    ok dom($admin)->at('main program-list'), 'and the page is there';
    preview($admin)->status_is(200);
    ok !dom($admin)->at('[data-hints]'), 'other text has none';
};

subtest "the admin's offer of a passkey waits" => sub {
    my $t = browser('admin');
    form_of($t);
    $t->get_ok('/offer-probe')->content_is('offered');
    for my $role (@ROLES) {
        preview( $t, as => $role )->status_is(200)->element_exists_not( '#passkey-offer', "a preview as $role shows no offer" );
    }
    $t->get_ok('/page-editor')->element_exists( '#passkey-offer', 'the next real page does' );
    $t->get_ok('/page-editor')->element_exists_not( '#passkey-offer', '... once' );
};

subtest 'only an admin may ask' => sub {
    # The process that reads a text says so in a file.
    my $notes = Mojo::File::tempfile();
    my $parse = CommonMark->can('parse_document');
    no warnings 'redefine';
    local *CommonMark::parse_document = sub (@args) { $notes->open('>>')->syswrite("read\n"); return $parse->(@args) };
    my sub reads () { return scalar split /\n/, $notes->slurp }
    my sub refused_ok ( $t, $what, $says, %but ) {
        preview( $t, %but )->status_is(403)->content_unlike( qr/$MARK|<form|<script|csrf/i, "$what: no page, no text and no form" );
        is said($t), $says, "$what: it is said why";
        framed_ok( $t, $what );
        return;
    }
    refused_ok( browser($_), "a $_", $NO_ADMIN ) for qw( staff parent student );
    refused_ok( browser(), 'a visitor', $SIGNED_OUT );
    refused_ok( browser('kilnyard admin'), "another tenant's admin", $NO_ADMIN );
    refused_ok( browser('platform admin'), 'an operator who is no member', $NO_ADMIN );
    refused_ok( browser( 'bareyard admin', 'bareyard' ), 'an admin of a tenant without the right', $NO_ADMIN, headers => headers('bareyard') );
    is reads(), 0, 'and no reading was started';

    preview( browser('kilnyard admin', 'kilnyard'), headers => headers('kilnyard') )->status_is( 200, 'but the other admin may ask at home' )->text_is( h1 => "$MARK words" );
    is reads(), 1, 'which reads the text once';

    # An address is no way to ask.
    for my $method (qw( GET HEAD PUT DELETE )) {
        $admin->tx( $admin->ua->start( $admin->ua->build_tx( $method => '/page-editor/preview?as=admin' => { %{ headers() }, 'X-CSRF-Token' => $admin->{preview_token} } ) ) );
        $admin->status_is( 404, $method );
        as_usual_ok( $admin, $method );
    }
};

subtest 'pressed after the sign-in ended' => sub {
    for my $case ( [ 'no sign-in' => undef, $SIGNED_OUT ], [ 'an old token' => 'admin', $SIGNED_OUT ], [ 'a parent since' => 'parent', $NO_ADMIN ] ) {
        my ( $what, $who, $says ) = @$case;
        my $t = browser('admin');
        my $form = form_of($t);
        $t->reset_session;
        $t->get_ok("/sign-in-probe/$who")->content_is('signed in') if defined $who;
        $t->post_ok( '/page-editor/preview' => headers() => form => $form )->status_is(403);
        is said($t), $says, "$what: it is said in the frame";
        framed_ok( $t, $what );
        $t->content_unlike( qr/$MARK|csrf|<form|<script/i, 'without the text, which is still in the box' );
        is_deeply $t->tx->res->cookies, [], 'and no session begins' if !defined $who;
    }

    # Another site's form is refused as everywhere.
    my $t = browser('admin');
    for my $headers ( {}, { Origin => 'https://elsewhere.test' }, { Origin => 'null' } ) {
        $t->post_ok( '/page-editor/preview' => $headers => form => { form_of($t)->%*, csrf_token => 'old' } )->status_is(403)
            ->element_exists( '[data-refusal="session"]', 'the refusal of every form, to ' . ( $headers->{Origin} // 'who does not say where from' ) )->content_unlike(qr/$MARK/);
    }
};

subtest 'the frame and the page around it have their own headers' => sub {
    for my $page ( $FRONT, $DETAILS ) {
        $admin->get_ok( Mojo::URL->new('/page-editor')->query( page => $page ) )->status_is(200)
            ->header_is( 'Content-Security-Policy' => $POLICY =~ s/frame-src js/frame-src 'self' js/r, "the editor of $page may hold a frame of this site" )
            ->header_is( 'X-Frame-Options' => 'DENY', 'and stands in none' );
    }
    preview($admin)->status_is(200);
    framed_ok( $admin, 'the preview' );
    is $admin->tx->res->headers->every_header($_)->@*, 1, "$_ is there once" for 'Content-Security-Policy', 'X-Frame-Options', 'Cache-Control';
};

subtest 'every other page keeps its headers' => sub {
    my $visitor = browser();
    for my $case (
        [ $admin, '/page-editor', 200 ], [ $admin, Mojo::URL->new('/page-editor')->query( page => $FRONT, view => 'history' ), 200 ],
        [ $visitor, '/', 200 ], [ $visitor, '/auth/login', 200 ], [ $visitor, '/no/such/page', 404 ], [ $visitor, '/dies-probe', 500 ],
        [ $admin, '/', 200 ], [ $admin, '/admin-dashboard', 200 ],
        ) {
        my ( $t, $path, $status ) = @$case;
        $t->get_ok($path)->status_is($status);
        as_usual_ok( $t, $path );
    }

    $visitor->post_ok( '/page-editor/any/pages' => headers() => form => { do => 'save', source => $MARK } )->status_is(403)->text_is( h1 => 'Nothing was saved' );
    as_usual_ok( $visitor, 'the page of a sign-in that ended' );

    $tenant->set_brand( $db, { logo => '<svg xmlns="http://www.w3.org/2000/svg"/>', logo_type => 'image/svg+xml' }, $user{admin}->id );
    my $logo = $visitor->get_ok('/')->tx->res->dom->at('[data-brand] img')->{src};
    $visitor->get_ok($logo)->status_is(200)->header_is( 'Content-Security-Policy' => q{default-src 'none'; style-src 'unsafe-inline'; sandbox}, 'a logo has its own' )
        ->header_is( 'X-Frame-Options' => 'DENY' )->header_is( 'Cache-Control' => 'public, max-age=31536000, immutable' );
};

subtest 'links have no address' => sub {
    for my $page ( $THEME->page_names->@* ) {
        my @seen_by = $page eq $FRONT ? @ROLES : $page =~ m{\Aoffer-withdrawal/} ? 'admin' : qw( staff admin );
        my $text    = $TEXT{$page} // $THEME->source($page);
        for my $role (@seen_by) {
            my $dom = dom( preview( $admin, page => $page, as => $role, source => "$text\n[a link](/classes) and [another](https://example.com/)\n" )->status_is(200) );
            my @links = $dom->find('a, area')->each;
            cmp_ok scalar @links, '>', 3, "$page as $role: there are links";
            is_deeply [ map { "$_" } grep { exists $_->{href} || exists $_->{'xlink:href'} || exists $_->{ping} } @links ], [], '... and none has an address';
            is $dom->find('link[rel=stylesheet][href]')->size, 3, '... but the stylesheets have';
            ok $dom->at('[data-brand]'), '... and the brand is there';
        }
    }
};

subtest 'nothing is stored' => sub {
    my $before = counts();
    cmp_ok scalar keys %$before, '>', 60, 'every table is counted';
    preview( $admin, as => $_ )->status_is(200) for @ROLES;
    preview( $admin, page => $DETAILS, as => 'staff' )->status_is(200);
    preview( $admin, source => "<b>\n" )->status_is(200);
    preview( browser('parent') )->status_is(403);
    preview( browser() )->status_is(403);
    is_deeply counts(), $before, 'none has another row';
};

subtest 'a made-up person cannot be asked for' => sub {
    my %MADE_UP = (
        'registry.made_up_role'  => 'admin', 'registry.may_start_workflow' => 1, 'registry.pages' => 1, 'registry.frame' => 'inside',
        'current_user[made_up]'  => 1, 'current_user[role]' => 'admin', 'current_user[id]' => $user{admin}->id, current_user => 'admin',
        role => 'admin', made_up_role => 'admin', is_example => 1, tenant_role => 'admin',
    );
    my sub asked ($path) { return Mojo::URL->new($path)->query(%MADE_UP) }
    for my $who ( 'staff', 'parent', undef ) {
        my $what = $who // 'a visitor';
        my $t = browser($who);
        preview( $t, %MADE_UP )->status_is( 403, "$what, at the preview" );
        $t->post_ok( asked('/page-editor/preview') => headers() => form => form_of($t) )->status_is( 403, '... and in its address' );
        $t->get_ok( asked('/page-editor') );
        isnt $t->tx->res->code, 200, '... and at the editor';
        $t->get_ok( asked('/') )->status_is(200);
        is_deeply menu_in( dom($t) ), menu_in( dom( browser($who)->get_ok('/') ) ), '... and the front page has their own menu';
        as_usual_ok( $t, '... and its headers' );

        # A step keeps what is posted, and gives it to its page.
        my $run = dom( $t->get_ok('/') )->at('form') ? $in_tenant->query('SELECT id FROM workflow_runs ORDER BY created_at DESC LIMIT 1')->array->[0] : undef;
        my $step = "/tenant-storefront/$run/program-listing";
        $t->post_ok( $step => headers() => form => { %MADE_UP, csrf_token => token($t) } );
        cmp_ok $t->tx->res->code, '<', 500, '... and a step takes the post';
        $t->get_ok($step);
        is_deeply menu_in( dom($t) ), menu_in( dom( browser($who)->get_ok('/') ) ), '... and shows them as they are' if $t->tx->res->code == 200;
    }

    # A step whose page is an .ep file gives it all that its run holds, each as a variable where it takes the place of nothing.
    my $staff  = browser('staff');
    my $theirs = menu_in( dom( $staff->get_ok('/location-management')->status_is(200) ) );
    my $run    = $in_tenant->query(q{SELECT r.id FROM workflow_runs r JOIN workflows w ON w.id = r.workflow_id WHERE w.slug = 'location-management' ORDER BY r.created_at DESC LIMIT 1})->array->[0];
    $in_tenant->query( 'UPDATE workflow_runs SET data = coalesce(data, $$ {} $$) || ?::jsonb WHERE id = ?', Mojo::JSON::to_json( { %MADE_UP, current_user => { role => 'admin', made_up => 1 } } ), $run );
    is_deeply menu_in( dom( $staff->get_ok("/location-management/$run/complete")->status_is(200) ) ), $theirs, 'a run that holds it all shows the staff their own menu';
    as_usual_ok( $staff, '... and has the usual headers' );

    # Nor does an admin's own post change who is shown.
    is_deeply menu_in( dom( preview( $admin, %MADE_UP, as => 'visitor' )->status_is(200) ) ), ['Sign in'], 'a visitor stays one, whatever is posted';

    my @sets = grep { $_->slurp =~ /made_up_role/ } Mojo::File->new('lib')->list_tree->grep(qr/\.pm\z/)->each;
    is_deeply [ sort map {"$_"} @sets ], [qw( lib/Registry.pm lib/Registry/Controller/PagePreview.pm )], 'one reads that key, and one sets it';
};

subtest 'programs and prices are the real ones' => sub {
    for my $role (@ROLES) {
        my $list = words_of( dom( preview( $admin, as => $role )->status_is(200) )->at('program-list') );
        like $list, qr/\Q$_\E/, "$role sees $_" for 'Real Chess Camp', 'Real Week', 'Real Hall', '$123', '7 spots left';
    }
};

subtest 'a visitor never sees what is only previewed' => sub {
    my $visitor = browser();
    my $saved   = dom( $visitor->get_ok('/')->status_is(200) )->at('main')->to_string;
    unlike $saved, qr/$MARK/, 'the storefront as it was saved';
    my sub unchanged_ok ($what) {
        my $now = dom( $visitor->get_ok('/')->status_is(200) );
        ok $now->at('program-list') && "$now" !~ /$MARK/, "$what: a visitor sees the storefront as it was";
        is_deeply menu_in($now), ['Sign in'], '... and is a visitor';
        return;
    }
    my $menu = menu_in( dom( $admin->get_ok('/page-editor')->status_is(200) ) );
    for my $role (@ROLES) {
        preview( $admin, as => $role )->status_is(200)->content_like(qr/$MARK/);
        unchanged_ok("after a preview as $role");
        is_deeply menu_in( dom( $admin->get_ok('/page-editor')->status_is(200) ) ), $menu, '... and the admin is the real one again';
    }

    # On one connection, one request after another, whoever sends them.
    my $one        = browser('admin');
    my $connection = preview( $one, as => 'parent' )->status_is(200)->tx->connection;
    $one->reset_session;
    is $one->get_ok('/')->status_is(200)->tx->connection, $connection, 'the same connection, now without a sign-in';
    $one->content_unlike( qr/$MARK/, '... has nothing of the preview' );
    is_deeply menu_in( dom($one) ), ['Sign in'], '... and nobody is signed in';

    # While it is being read.
    my ( $meanwhile, $previewed );
    my $child  = reading_child();
    my $asked  = $admin->ua->post_p( '/page-editor/preview' => headers() => form => form_of( $admin, as => 'student', source => $TEXT{$FRONT} . '*a ' x 20_000 ) )
        ->then( sub ($tx) { $previewed = $tx } );
    my $visits = $child->then( sub ($pid) {
        kill STOP => $pid;
        return $visitor->ua->get_p('/')->then( sub ($tx) { $meanwhile = $tx; ok !$previewed, 'the visitor is answered while the page is read'; kill CONT => $pid } );
    } );
    Mojo::Promise->all( $asked, $visits )->wait;
    is $meanwhile->res->code, 200, 'the visitor has a page';
    ok $meanwhile->res->dom->at('program-list') && $meanwhile->res->text !~ /$MARK/, '... as it was saved';
    like $previewed->res->text, qr/$MARK/, 'and the admin has the preview';
    unchanged_ok('after it');

    # Also with the tenant's own pages, which are kept once read.
    Registry::DAO::ThemeSettings->save( $in_tenant, { version => $THEME->number, is_own => 1 } );
    $in_tenant->query( 'INSERT INTO theme_pages (page, source, base_version, saved_by) VALUES (?, ?, ?, ?)', $FRONT, "# Saved words\n\n" . $THEME->source($FRONT), $THEME->number, $user{admin}->id );
    preview($admin)->status_is(200)->text_is( h1 => "$MARK words" );
    $visitor->get_ok('/')->status_is(200)->text_is( h1 => 'Saved words', 'the page that is kept is the saved one' );
    preview($admin)->status_is(200)->text_is( h1 => "$MARK words" );
    $visitor->get_ok('/')->status_is(200)->text_is( h1 => 'Saved words', '... and stays it' );
};

# A preview is written in the one process that serves everybody. The limiter is switched off for the other subtests.
subtest 'a tenant may ask for ten previews in a minute' => sub {
    local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 0;
    my $notes = Mojo::File::tempfile();
    my $parse = CommonMark->can('parse_document');
    no warnings 'redefine';
    local *CommonMark::parse_document = sub (@args) { $notes->open('>>')->syswrite("read\n"); return $parse->(@args) };
    my sub reads () { return scalar split /\n/, $notes->slurp }
    my sub wait_ok ( $t, $what ) {
        $t->status_is( 429, "$what: not now" )->header_like( 'Retry-After' => qr/\A(?:[1-9]|[1-5]\d|60)\z/, '... but in a minute at most' );
        is said($t), 'Your site has asked for ten previews within a minute. Wait a minute, and press Preview again. Your text is still in the box.', '... which is said in words';
        framed_ok( $t, $what );
        $t->content_unlike( qr/$MARK|csrf|<form|<script/i, '... with nothing of the text' );
        return;
    }

    # A second admin of the same tenant.
    my $second = Registry::DAO::User->create( $db, { username => 'clayhouse_second', name => 'Second Admin', user_type => 'admin', email => 'second@clayhouse.test' } );
    $tenant->add_user( $db, $second, 0, 'admin' );
    $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', 'clayhouse', $second->id );
    local $user{'second admin'} = $second;
    my @admins = ( browser('admin'), browser('second admin') );
    my ( $parent, $visitor, $elsewhere ) = ( browser('parent'), browser(), browser( 'kilnyard admin', 'kilnyard' ) );
    form_of($_) for @admins, $parent, $visitor, $elsewhere;    # each opens the editor

    # Who may not ask uses up nothing.
    preview($_)->status_is(403) for ( $parent, $visitor ) x 6;

    preview( $admins[ $_ % 2 ] )->status_is( 200, "preview $_" )->text_is( h1 => "$MARK words" ) for 1 .. 10;
    is reads(), 10, 'each is read';
    for my $t (@admins) { wait_ok( preview($t), 'the eleventh, whoever asks' ) }

    # The limit comes first: before the page is looked for, and before a request that was cut is.
    wait_ok( preview( $admins[0], page => 'no/page' ),    'for a page that is not there' );
    wait_ok( preview( $admins[0], as   => 'nobody' ),     'as somebody who is not there' );
    wait_ok( preview( $admins[0], source => 'a' x 200_000 ), 'of a text that is too long' );
    is reads(), 10, 'and none of these is read';
    preview($parent)->status_is(403);
    is said($parent), $NO_ADMIN, 'who may not ask is told that, and not to wait';

    preview( $elsewhere, headers => headers('kilnyard') )->status_is( 200, 'another tenant is not held up' )->text_is( h1 => "$MARK words" );
    for my $path ( '/', '/page-editor', Mojo::URL->new('/page-editor')->query( page => $FRONT ), '/admin-dashboard' ) {
        $admins[0]->get_ok($path)->status_is( 200, "nor is $path" );
        $admins[0]->header_is( 'Retry-After' => undef );
    }
    $visitor->get_ok('/')->status_is( 200, 'nor a visitor' );

    # Once the minute is over.
    local $Registry::Middleware::RateLimit::WINDOW_SECONDS = 0;
    preview( $admins[0] )->status_is(200)->text_is( h1 => "$MARK words" );
};

# Everybody waits while the server writes the page, and it is never read there.
subtest "a tenant's presses of Save hold up no other" => sub {
    local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 0;
    local $Registry::Middleware::RateLimit::WINDOW_SECONDS = 600;    # no minute ends in the middle, however slow the machine
    my sub save ( $t, $slug = 'clayhouse' ) {
        my $form = dom( $t->get_ok( Mojo::URL->new('/page-editor')->query( page => $FRONT ) )->status_is(200) )->at('form[data-page-form]');
        my %fields = map { $_->{name} => $_->{value} } $form->find('input[type=hidden]')->each;
        $t->post_ok( $form->{action} => headers($slug) => form => { %fields, source => "# $MARK\n", do => 'save', make_own => 1 } )->status_is(200);
        return said($t);
    }
    my $t = browser('admin');
    like save($t), qr/\ANothing is saved\./, "press $_ is read" for 1 .. 20;
    like save($t), qr/\AYour pages were saved or put back too often within a minute, so nothing is saved\./, 'the next is not';

    # Going back is read like a save, so it counts too.
    for my $do (qw( put-back start-again )) {
        my $form = dom( $t->get_ok( Mojo::URL->new('/page-editor')->query( page => $FRONT ) )->status_is(200) )->at('form[data-page-form]');
        my $token = $form->at('input[name=csrf_token]')->{value};
        $t->post_ok( $form->{action} => headers() => form => { csrf_token => $token, page => $FRONT, do => $do, opened => '', make_own => 1 } )->status_is(200);
        is said($t), 'Your pages were saved or put back too often within a minute, so nothing was changed. Wait a minute, and press the button again.', "nor is $do";
    }
    like save( browser('admin') ), qr/\AYour pages were saved or put back too often/, 'wherever it is pressed';
    like save( browser( 'kilnyard admin', 'kilnyard' ), 'kilnyard' ), qr/\ANothing is saved\./, 'another tenant is not held up';
};

subtest 'the longest text does not hold the server for long' => sub {
    my $parses = 0;
    my $parse  = CommonMark->can('parse_document');
    my $here   = $$;
    no warnings 'redefine';
    local *CommonMark::parse_document = sub (@args) { $parses++ if $$ == $here; return $parse->(@args) };
    for my $case ( [ 'list marks' => "* * * * * * a\n\n", 45_000 ], [ emphasis => '*a* ', 45_000 ], [ links => "[a](/b \"c\") ", 90_000 ], [ quotes => ( '> ' x 18 ) . "a\n\n", 90_000 ] ) {
        my ( $what, $piece, $length ) = @$case;
        my $text = $piece x int( $length / length $piece ) . "\n\n``` program-list\n```\n";
        cmp_ok least_cpu_time( 2.5, sub { preview( $admin, source => $text )->status_is(200) } ), '<', 2.5, "$what";
        ok dom($admin)->at('program-list, .page-errors'), '... has an answer';
    }
    is $parses, 0, 'and this process parsed none of them';
};

done_testing;
