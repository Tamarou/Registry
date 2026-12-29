#!/usr/bin/env perl
# ABOUTME: A save whose sign-in ended is answered with the typed text, to copy, in each of the ways that a sign-in can end; any other button is told.
# ABOUTME: That page begins no session, holds nothing that saves, and is given to a request of this address only.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use utf8;
use warnings;
use lib qw(lib t/lib);

use Mojo::URL;
use Mojo::Util qw(url_escape);
use Test::Mojo;
use Test::More;
use Test::Registry::Audiences;
use Test::Registry::CpuTime qw(least_cpu_time);
use Test::Registry::DB;
use Test::Registry::Helpers qw(import_all_workflows);
use Registry::DAO::User;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw( output failure_output todo_output );

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $audiences = Test::Registry::Audiences->new( db => $db, slug => 'clayhouse' );
my $tenant    = $audiences->tenant;
my $in_tenant = $dao->connect_schema('clayhouse')->db;
my %user      = map { $_->[0] => $_->[1] } $audiences->audiences;

# A second admin of the same tenant.
$user{second} = Registry::DAO::User->create( $db, { username => 'clay_second', name => 'Second Admin', user_type => 'admin', email => 'second@clayhouse.test' } );
$tenant->add_user( $db, $user{second}, 0, 'admin' );
$db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', 'clayhouse', $user{second}->id );

# One application for every browser here. A sign-in is a real one: its session, in the browser's cookie.
my $app = Test::Mojo->new('Registry')->app;
{
    my $routes = $app->routes;
    my $before = $routes->children->@*;
    $routes->get('/sign-in-probe/#who')->to( cb => sub ($c) {
        $c->session( user_id => $user{ $c->stash('who') }->id );
        $c->render( text => 'signed in' );
    } );

    # Ahead of the /:workflow catch-alls.
    unshift $routes->children->@*, splice $routes->children->@*, $before;
}

# All that is logged, at the level that tells the most, which each request's own log takes from the environment.
my @logged;
$ENV{LOG_LEVEL} = 'trace';
$app->log->level('trace')->unsubscribe('message');
$app->log->on( message => sub ( $, $level, @lines ) { push @logged, "[$level] @lines" } );

my $FRONT = 'tenant-storefront/program-listing';
my %HOST  = ( Host => $audiences->tenant_host );
my $OWN   = 'http://' . $audiences->tenant_host;

# In every text that is typed here. No token holds it, because tokens are hexadecimal.
my $MARK = 'xyzzy';
my $TEXT = "# $MARK\n\nwords that nobody has saved\n";

# What the page says, by how the sign-in ended.
my %SAYS = (
    signed_out => 'You were signed out, so nothing was saved. Copy your text, sign in, and paste it into the page again.',
    no_admin   => 'You are not signed in as an admin of this site, so nothing was saved. Copy your text.',
    other      => 'Somebody else is signed in now, so nothing was saved. Copy your text.',
);
# The page that every other form gets (t/controller/session-ended-page.t), which shows nothing of what was sent.
my $REFUSED = '[data-refusal="session"]';

# The buttons of the editor that send no text, and what the page says to them.
my @WORDS     = qw( put-back start-again use-shipped use-own );
my %UNCHANGED = (
    signed_out => 'You were signed out, so nothing was changed.',
    no_admin   => 'You are not signed in as an admin of this site, so nothing was changed.',
    other      => 'Somebody else is signed in now, so nothing was changed.',
);

my sub browser () {
    my $t = Test::Mojo->new($app);
    $t->ua->max_redirects(0);
    return $t;
}
my sub sign_in ( $t, $who ) { $t->get_ok( "/sign-in-probe/$who" => {%HOST} )->content_is('signed in'); return }

# A token of the browser's session as it is now, from a page of the kind that anyone may open.
my sub token ($t) { return $t->get_ok( '/auth/login' => {%HOST} )->status_is(200)->tx->res->dom->at('input[name=csrf_token]')->{value} }

# A browser in which an admin has the editor open, and the form there: { action, fields }.
my sub opened ( $who = 'tenant admin' ) {
    my $t = browser();
    sign_in( $t, $who );
    my $form = $t->get_ok( Mojo::URL->new('/page-editor')->query( page => $FRONT ) => {%HOST} )->status_is(200)->tx->res->dom->at('form[data-page-form]');
    my %fields = map { $_->{name} => $_->{value} } $form->find('input[type=hidden]')->each;
    return ( $t, { action => $form->{action}, fields => { %fields, make_own => 1, do => 'save', source => $TEXT } } );
}

# Sends the form with these fields in place of its own, with the line ends and the Origin that a browser sends.
my sub send_form ( $t, $form, %but ) {
    my $headers = delete $but{headers} // { Origin => $OWN };
    my %fields  = ( $form->{fields}->%*, %but );
    delete @fields{ grep { !defined $fields{$_} } keys %fields };
    $fields{source} = $fields{source} =~ s/\n/\r\n/gr if defined $fields{source};
    return $t->post_ok( $form->{action} => { %HOST, %$headers } => form => \%fields );
}

# What a browser takes from the textarea: it makes all line ends one kind, and drops the first line break.
my sub text_in ($t) { my $box = $t->tx->res->dom->at('textarea[readonly]'); return $box && $box->text =~ s/\r\n?/\n/gr =~ s/\A\n//r }
my sub words   ($t) { return $t->tx->res->dom->at('body')->all_text =~ s/\s+/ /gr }

my sub shown_ok ( $t, $why, $text = $TEXT ) {
    $t->status_is(403)->header_is( 'Cache-Control' => 'no-store' )->content_type_like(qr{\Atext/html});
    ok( ( text_in($t) // '' ) eq $text, "$why: the text is there, to the letter" );
    my $said = words($t);
    for my $each ( sort keys %SAYS ) {
        my $is_said = index( $said, $SAYS{$each} ) >= 0;
        ok $each eq $why ? $is_said : !$is_said, "$why: the words for $each are " . ( $each eq $why ? 'there' : 'not' );
    }
    return;
}
my sub told_ok ( $t, $why, $what ) {
    $t->status_is( 403, $what )->header_is( 'Cache-Control' => 'no-store' )->content_type_like(qr{\Atext/html});
    $t->text_is( h1 => 'Nothing was changed' )->text_is( '[role=alert]' => $UNCHANGED{$why} );
    $t->element_exists( 'a[href="/auth/login"]', 'with the way to sign in' );
    $t->content_unlike( qr/<form|csrf|<script|<button|<input|<textarea|Copy|your text/i, 'and nothing that sends, and no box' );
    return;
}
my sub is_cut ($t) { return words($t) =~ /Only the first 102,400 characters/ ? 1 : 0 }
my sub nothing_stored_ok () { return is $in_tenant->query('SELECT count(*) FROM theme_pages')->array->[0], 0, 'nothing is stored' }

subtest 'no sign-in and an old token' => sub {
    my ( $t, $form ) = opened();
    $t->reset_session;
    shown_ok( send_form( $t, $form ), 'signed_out' );
    my $link = $t->tx->res->dom->at('a[href="/auth/login"]');
    is_deeply [ @$link{qw( target rel )} ], [qw( _blank noopener )], 'signing in opens a new tab, so the text stays';
    $t->element_exists( 'label[for="' . $t->tx->res->dom->at('textarea')->{id} . '"]', 'the box has a label' );

    sign_in( $t, 'tenant admin' );
    shown_ok( send_form( $t, $form ), 'signed_out' );
    token($t);
    shown_ok( send_form( $t, $form ), 'signed_out' );
    nothing_stored_ok();

    # The way back that the page tells of.
    send_form( $t, $form, csrf_token => token($t), source => undef )->status_is( 200, 'with a good token the editor answers' );
};

subtest 'signed out with a good token' => sub {
    my ( $t, $form ) = opened();
    $t->reset_session;
    shown_ok( send_form( $t, $form, csrf_token => token($t) ), 'signed_out' );
    $t->header_is( Location => undef, 'and no redirect' );
    nothing_stored_ok();
};

subtest 'somebody else signed in meanwhile' => sub {
    my ( $t, $form ) = opened();
    $t->reset_session;
    sign_in( $t, 'second' );
    shown_ok( send_form( $t, $form, csrf_token => token($t) ), 'other' );
    nothing_stored_ok();
    send_form( $t, $form, csrf_token => token($t), do => 'no-such' )->status_is( 404, 'what is no button of the editor is refused as before' );
};

subtest 'a button that sends no text says that nothing was changed' => sub {
    my ( $t, $form ) = opened();
    $form->{fields}->@{qw( source make_own )} = ();
    $t->reset_session;
    for my $do (@WORDS) {
        told_ok( send_form( $t, $form, do => $do ), 'signed_out', "$do, no sign-in and an old token" );
        is_deeply $t->tx->res->cookies, [], 'no session begins';
    }
    my $token = token($t);
    told_ok( send_form( $t, $form, do => $_, csrf_token => $token ), 'signed_out', "$_, a good token" ) for @WORDS;

    sign_in( $t, 'tenant parent' );
    $token = token($t);
    told_ok( send_form( $t, $form, do => $_, csrf_token => $token ), 'no_admin', "$_, a parent" ) for @WORDS;
    $t->reset_session;
    sign_in( $t, 'second' );
    $token = token($t);
    told_ok( send_form( $t, $form, do => $_, csrf_token => $token ), 'other', "$_, another admin" ) for @WORDS;
    nothing_stored_ok();

    # A request of another site, a word that is none, and another address.
    $t->reset_session;
    for my $do (@WORDS) {
        for my $headers ( {}, { Origin => 'null' }, { Origin => 'http://elsewhere.test' } ) {
            send_form( $t, $form, do => $do, headers => $headers )->status_is( 403, "$do from elsewhere" )->element_exists($REFUSED)->content_unlike(qr/$MARK/);
        }
        send_form( $t, { %$form, action => $_ }, do => $do )->status_is( 403, "$do at $_" )->element_exists($REFUSED)->content_unlike(qr/$MARK/) for qw( /page-editor /location-management );
    }
    send_form( $t, $form, do => $_ )->status_is( 403, 'no word of the editor' )->element_exists($REFUSED)->content_unlike(qr/$MARK/) for undef, '', 'no-such', 'Put-back', "put-back\n";
};

subtest 'an admin who is no admin any more' => sub {
    my ( $t, $form ) = opened();
    my $set_role = sub ($role) { $db->query( 'UPDATE registry.tenant_users SET role = ? WHERE tenant_id = ? AND user_id = ?', $role, $tenant->id, $user{'tenant admin'}->id ) };
    is $set_role->('staff')->rows, 1, 'the membership is another';
    shown_ok( send_form( $t, $form ), 'no_admin' );
    nothing_stored_ok();
    $set_role->('admin');

    ( $t, $form ) = opened();
    $t->reset_session;
    sign_in( $t, 'tenant parent' );
    shown_ok( send_form( $t, $form, csrf_token => token($t) ), 'no_admin' );
    shown_ok( send_form( $t, $form ), 'no_admin' );
    nothing_stored_ok();
};

subtest 'the text is whole and only text' => sub {
    my ( $t, $form ) = opened();
    $t->reset_session;
    my $hostile = "\n\n  $MARK é ü \x{1f3fa} \x{645}\x{631}</textarea><script>alert(1)</script><form>&amp;&lt;\"'\n<%= die 'ran' %>\n% die 'ran';\n{{tenant.name}}\n";
    my $long    = $hostile . 'a word ' x 20_000;
    my $whole   = substr $long, 0, 100_000;
    shown_ok( send_form( $t, $form, source => $whole ), 'signed_out', $whole );
    ok !is_cut($t), 'and it does not say that some is missing';

    my $most = substr $long, 0, 102_400;
    shown_ok( send_form( $t, $form, source => "${most}b" ), 'signed_out', $most );
    ok is_cut($t), 'one character more is cut, and it says so';
    shown_ok( send_form( $t, $form, source => '' ), 'signed_out', '' );
    ok !is_cut($t), 'an empty text is whole too';
};

subtest 'line ends do not make the text too long' => sub {
    my ( $t, $form ) = opened();
    $t->reset_session;
    for my $line ( "\n", "a\n" ) {
        my $most = $line x ( 102_400 / length $line );
        shown_ok( send_form( $t, $form, source => $most ), 'signed_out', $most );
        ok !is_cut($t), 'none is said to be missing';
        shown_ok( send_form( $t, $form, source => "$most\n" ), 'signed_out', $most );
        ok is_cut($t), 'one line end more is cut, and it says so';
    }
};

subtest 'the page holds no form and no token and sets no cookie' => sub {
    my ( $t, $form ) = opened();
    my $held_ok = sub ($what) {
        $t->status_is(403)->content_unlike( qr/<form|csrf|<script|<button|<input/i, "$what: nothing that sends, and no script" );
        ok defined text_in($t), "$what: the text is there";
        return;
    };
    $t->reset_session;
    send_form( $t, $form );
    $held_ok->('no session');
    is_deeply $t->tx->res->cookies, [], 'no cookie for a request that brought none';

    send_form( $t, $form, csrf_token => token($t) );
    $held_ok->('a session without a sign-in');
    $t->reset_session;
    sign_in( $t, 'second' );
    send_form( $t, $form, csrf_token => token($t) );
    $held_ok->('another admin');
    $t->get_ok( '/page-editor' => {%HOST} )->status_is( 200, 'who is still signed in' );
};

subtest 'another site gets the plain refusal' => sub {
    my ( $t, $form ) = opened();
    $t->reset_session;
    my $host  = $audiences->tenant_host;
    my %other = (
        'another host'                   => { Origin  => 'http://elsewhere.test' },
        'another tenant'                 => { Origin  => 'http://kilnyard.localhost' },
        'another port'                   => { Origin  => "$OWN:81" },
        'another scheme'                 => { Origin  => "https://$host" },
        'null'                           => { Origin  => 'null' },
        'none'                           => {},
        'a Referer of another host'      => { Referer => "http://elsewhere.test/$host" },
        'null, with a Referer of ours'   => { Origin  => 'null', Referer => "$OWN/page-editor" },
        'theirs, with a Referer of ours' => { Origin  => 'http://elsewhere.test', Referer => "$OWN/page-editor" },
    );
    for my $what ( sort keys %other ) {
        send_form( $t, $form, headers => $other{$what} )->status_is( 403, $what )->element_exists($REFUSED)->content_unlike(qr/$MARK/);
        is_deeply $t->tx->res->cookies, [], 'and no session begins';
    }
    shown_ok( send_form( $t, $form, headers => { Referer => "$OWN/page-editor?page=$FRONT" } ), 'signed_out' );

    # With a good token too, where the refusal is another.
    my $token = token($t);
    send_form( $t, $form, csrf_token => $token, headers => $other{'another host'} )->status_is(302)->header_is( Location => '/auth/login' );
    sign_in( $t, 'second' );
    send_form( $t, $form, csrf_token => $token, headers => $other{none} )->status_is(404)->content_unlike(qr/$MARK/);
};

subtest 'the text comes back behind the proxy' => sub {
    local $ENV{MOJO_REVERSE_PROXY} = 1;
    my ( $t, $form ) = opened();
    $t->reset_session;
    my %proxied = ( 'X-Forwarded-Proto' => 'https' );
    shown_ok( send_form( $t, $form, headers => { %proxied, Origin => 'https://' . $audiences->tenant_host } ), 'signed_out' );
    send_form( $t, $form, headers => { %proxied, Origin => $OWN } )->status_is( 403, 'http is another address' )->element_exists($REFUSED)->content_unlike(qr/$MARK/);
};

subtest 'every other address refuses as before' => sub {
    for my $who ( undef, 'tenant staff' ) {
        my $t = browser();
        sign_in( $t, $who ) if $who;
        my $is = $who // 'signed out';
        for my $path (qw( /location-management /page-editor /page-editor/00000000-0000-4000-8000-000000000000/pages )) {
            my $form = { action => $path, fields => { do => 'no-such', source => $TEXT } };
            send_form( $t, $form )->status_is( 403, "$path, $is, without a token" )->element_exists($REFUSED)->content_unlike(qr/$MARK/);
        }
        my $token = token($t);
        for my $path (qw( /page-editor /page-editor/00000000-0000-4000-8000-000000000000/pages )) {
            send_form( $t, { action => $path, fields => { do => 'no-such', source => $TEXT, csrf_token => $token } } );
            if ($who) { $t->status_is( 403, "$path, $is" )->text_is( '.error-reference' => '403 Forbidden' ) }
            else      { $t->status_is( 302, "$path, $is" )->header_is( Location => '/auth/login' ) }
            $t->content_unlike(qr/$MARK/);
        }
    }

    # A save anywhere else, and one that sent no text.
    my $t = browser();
    for my $path (qw( /location-management /page-editor /page-editors/a/pages )) {
        send_form( $t, { action => $path, fields => { do => 'save', source => $TEXT } } )->status_is( 403, "a save at $path" )->element_exists($REFUSED)->content_unlike(qr/$MARK/);
    }
    my $save = { action => '/page-editor/a/pages', fields => { do => 'save' } };
    send_form( $t, $save )->status_is( 403, 'a save without a text' )->element_exists($REFUSED)->content_unlike(qr/$MARK/);
    $t->put_ok( $save->{action} => { %HOST, Origin => $OWN } => form => { do => 'save', source => $TEXT } )->status_is( 403, 'a PUT' )->element_exists($REFUSED)->content_unlike(qr/$MARK/);
};

# Sends these fields in this order, as a browser does, and returns the answer.
my sub send_encoded ( $t, $form, @names ) {
    my $body = join '&', map { "$_=" . url_escape $form->{fields}{$_} } @names;
    my $ua   = $t->ua;
    $t->tx( $ua->start( $ua->build_tx( POST => $form->{action} => { %HOST, Origin => $OWN, 'Content-Type' => 'application/x-www-form-urlencoded' } => $body ) ) );
    return $t->tx->res;
}

subtest 'a request that is cut says so' => sub {
    my ( $t, $form ) = opened();
    $form->{fields}{source} = "$MARK " . 'x' x ( 17 * 1024 * 1024 );
    for my $order ( [qw( csrf_token page source do )], [qw( do source csrf_token )] ) {
        $t->reset_session;
        for my $case ( [ 'signed_out', 'no session' ], [ 'signed_out', 'a good token' ], [ 'other', 'another admin' ] ) {
            my ( $why, $what ) = @$case;
            sign_in( $t, 'second' ) if $why eq 'other';
            $form->{fields}{csrf_token} = token($t) if $what ne 'no session';
            next if $what ne 'no session' && $order->[0] ne 'csrf_token';    # its token does not arrive
            my $res = send_encoded( $t, $form, @$order );
            is $res->code, 403, "@$order, $what: it is refused";
            ok index( words($t), $SAYS{$why} ) >= 0, 'with what became of the sign-in';
            like words($t), qr/What you sent is too long to show here\. Press Back to have your text whole/, 'and says that it was cut';
            ok !$t->tx->res->dom->at('textarea'), 'the part that came is not shown as if it were whole';
        }
    }
    $form->{action} = '/location-management';
    ok +( grep { $_->dom->at($REFUSED) && $_->body !~ /$MARK/ } send_encoded( browser(), $form, qw( source do ) ) ), 'nowhere else';
    nothing_stored_ok();
};

subtest 'a text far over the limit does not hold the server up' => sub {
    my ( $t, $form ) = opened();
    $t->reset_session;
    my $many = 15_500_000;
    my $part = 'part-of-a-form';
    my %text = ( 'line breaks' => "\n" x $many, x => 'x' x $many, ampersands => '&' x $many, 'carriage returns' => "\r" x $many, 'both line ends' => "\r\n" x ( $many / 2 ) );
    for my $what ( sort keys %text ) {
        my $body = join( '', map {"--$part\r\nContent-Disposition: form-data; name=\"$_->[0]\"\r\n\r\n$_->[1]\r\n"} [ source => $text{$what} ], [ do => 'save' ] ) . "--$part--\r\n";
        my $ua   = $t->ua;
        my $time = least_cpu_time( 1, sub {
            $t->tx( $ua->start( $ua->build_tx( POST => $form->{action} => { %HOST, Origin => $OWN, 'Content-Type' => "multipart/form-data; boundary=$part" } => $body ) ) );
        } );
        my $most = substr $text{$what} =~ s/\r\n?/\n/gr, 0, 102_400;
        shown_ok( $t, 'signed_out', $most );
        ok is_cut($t), "$what: it says that some is missing";
        cmp_ok $time, '<', 1, 'in less than a second of the processor';
    }
};

subtest 'nothing is stored or logged' => sub {
    ok scalar( grep {/\A\[trace\]/} @logged ), 'the log tells of the requests above, at its most talkative';
    is_deeply [ map { substr $_, 0, 300 } grep {/$MARK/i} @logged ], [], 'and no line holds what was typed';

    my $tables = $db->query(q{SELECT quote_ident(table_schema) || '.' || quote_ident(table_name) FROM information_schema.tables
         WHERE table_type = 'BASE TABLE' AND table_schema NOT IN ('pg_catalog', 'information_schema') ORDER BY 1})->arrays->flatten;
    ok $tables->first( sub { $_ eq 'clayhouse.workflow_runs' } ), 'the runs of the tenant are among the tables';
    is_deeply $tables->grep( sub { $db->query( "SELECT EXISTS (SELECT 1 FROM $_ t WHERE t::text ILIKE ?)", "%$MARK%" )->array->[0] } )->to_array, [], 'and no table does';
};

done_testing;
