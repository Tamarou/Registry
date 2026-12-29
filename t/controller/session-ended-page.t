#!/usr/bin/env perl
# ABOUTME: A form sent after its session has gone is refused with a page: what happened, that nothing was saved, and the ways on.
# ABOUTME: That page shows nothing of what was sent, begins no session, and leads nowhere but to this site.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use utf8;
use warnings;
use lib qw(lib t/lib);

use Mojo::Util qw(url_escape);
use Test::Mojo;
use Test::More;
use Test::Registry::Audiences;
use Test::Registry::DB;
use Test::Registry::Helpers qw(import_all_workflows);

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $audiences = Test::Registry::Audiences->new( db => $dao->db, slug => 'clayhouse' );
my %who       = map { $_->[0] => { user => $_->[1], host => $_->[2] } } $audiences->audiences;

# A sign-in is a real one: its session, in the browser's cookie.
my $app = Test::Mojo->new('Registry')->app;
{
    my $routes = $app->routes;
    my $before = $routes->children->@*;
    $routes->get('/sign-in-probe/#who')->to( cb => sub ($c) {
        $c->session( user_id => $who{ $c->stash('who') }{user}->id );
        $c->render( text => 'signed in' );
    } );
    unshift $routes->children->@*, splice $routes->children->@*, $before;    # ahead of the /:workflow catch-alls
}

my $MARK = 'xyzzy';    # in all that is typed here

# A browser of $who, at the first page with a form that $path leads to: ( $t, { url, action, fields, host } ).
my sub opened ( $who, $path ) {
    my $t    = Test::Mojo->new($app);
    my $host = $who{$who}{host};
    $t->ua->max_redirects(0);
    $t->get_ok( "/sign-in-probe/$who" => { Host => $host } )->content_is('signed in') if $who{$who}{user};
    for ( 1 .. 4 ) {
        $t->get_ok( $path => { Host => $host } );
        last if $t->tx->res->code != 302;
        $path = Mojo::URL->new( $t->tx->res->headers->location )->path_query;
    }
    $t->status_is(200);
    my $form = $t->tx->res->dom->find('main form')->first( sub { $_->at('input[name=csrf_token]') } ) or die "no form at $path";
    return ( $t, { url => $path, action => $form->{action} || $path, host => $host, token => $form->at('input[name=csrf_token]')->{value} } );
}

# Sends it as a browser does.
my sub send_form ( $t, $form, %headers ) {
    my $own = "http://$form->{host}";
    my %all = ( Host => $form->{host}, Origin => $own, Referer => "$own$form->{url}", %headers );
    delete @all{ grep { !defined $all{$_} } keys %all };
    return $t->post_ok( $form->{action} => \%all => form => { csrf_token => $form->{token}, name => $MARK, return_to => "//$MARK.example" } )->status_is(403);
}
my sub words ($t) { ( $t->tx->res->dom->at('body') // $t->tx->res->dom )->all_text =~ s/\s+/ /gr =~ s/ (?=[.,])//gr }
my sub links ($t) { +{ $t->tx->res->dom->find('main a')->map( sub { $_->all_text => $_->{href} } )->each } }

# True of every such page, whatever led to it.
my sub safe_ok ( $t, $what ) {
    # One that is there is kept: its cookie comes with every answer.
    $t->header_is( 'Set-Cookie' => undef, "$what: no session begins" ) if !$t->tx->req->cookie('mojolicious');
    $t->header_is( 'Cache-Control' => 'private', "$what: kept by the browser alone, which shows it again on Forward" );
    $t->content_unlike( qr/$MARK/,               "$what: nothing that was sent is shown" );
    $t->content_unlike( qr/<form|csrf|<input/i, "$what: nothing here sends anything" );
    is_deeply [ grep { !m{\A/(?![/\\])} } $t->tx->res->dom->find('main a, header a')->map( attr => 'href' )->each ], [], "$what: every link stays on this site";
    return;
}
my sub page_ok ( $t, $what, $why ) {
    $t->content_type_like(qr{\Atext/html})->text_is( 'main h1' => 'Nothing was saved' )->element_exists('[data-brand]');
    like words($t), $why, "$what: it says why";
    like words($t), qr/If you typed something, your browser may still have it: press Back to look, and copy what you want to keep\./, "$what: and how to get the text back";
    safe_ok( $t, $what );
    return;
}
my $ENDED   = qr/Your session had ended when you sent this, so we could not take it\./;
my $OTHER   = qr/We could not match what you sent to your session, so we did not take it\. That can happen when a page was opened before you last signed in or out\./;
my $STRANGE = qr/We could not tell that this came from a page of this site/;

subtest 'a visitor in the middle of signup starts again, because their run was their session\'s' => sub {
    my ( $t, $form ) = opened( 'visitor, platform', '/tenant-signup' );
    if ( $form->{url} !~ m{/[0-9a-f-]{36}/} ) {    # the first page: go one on
        $t->post_ok( $form->{action} => { Host => $form->{host} } => form => { csrf_token => $form->{token} } )->status_is(302);
        $form->{url} = $form->{action} = Mojo::URL->new( $t->tx->res->headers->location )->path_query;
    }
    like $form->{url}, qr{\A/tenant-signup/[0-9a-f-]{36}/}, 'the page is one of a run';
    $t->reset_session;
    page_ok( send_form( $t, $form ), 'visitor', $ENDED );
    is_deeply links($t), { 'Start again' => '/tenant-signup', 'Sign in again' => '/auth/login?return_to=' . url_escape( $form->{url} ) }, 'the ways on';
    like words($t), qr/If you were signed in, sign in again\. If not, start again\./, 'and which is whose';
    $t->get_ok( $form->{url} => { Host => $form->{host} } )->status_is( 404, 'the page itself is gone with the session' );
    $t->get_ok( '/tenant-signup' => { Host => $form->{host} } )->status_is( 200, 'and starting again works' );
};

for my $case (
    [ 'tenant parent',  '/session-checkout' ],
    [ 'tenant admin',   '/location-management' ],
    [ 'platform admin', '/user-creation' ],
) {
    my ( $who, $path ) = @$case;
    subtest "a $who whose session ended signs in again, back to the page" => sub {
        my ( $t, $form ) = opened( $who, $path );
        $t->reset_session;
        page_ok( send_form( $t, $form ), $who, $ENDED );
        my $sign_in = links($t)->{'Sign in again'};
        is $sign_in, '/auth/login?return_to=' . url_escape( $form->{url} ), 'the sign-in leads back';
        $t->get_ok( $sign_in => { Host => $form->{host} } )->status_is( 200, 'the sign-in opens' );

        $t->get_ok( "/sign-in-probe/$who" => { Host => $form->{host} } );
        page_ok( send_form( $t, $form ), "$who, signed in again", $OTHER );
        is_deeply links($t), { 'Load the page again' => $form->{url} }, 'then the page is all there is to load';
        $t->get_ok( $form->{url} => { Host => $form->{host} } )->status_is( 200, 'and it opens' );
    };
}

subtest 'a wrong token in a good session is told only that' => sub {
    my ( $t, $form ) = opened( 'visitor, platform', '/tenant-signup' );
    $t->post_ok( $form->{action} => { Host => $form->{host} } => form => { csrf_token => $form->{token} } )->status_is(302);
    $form->{url} = $form->{action} = Mojo::URL->new( $t->tx->res->headers->location )->path_query;
    $form->{token} = 'wrong';
    page_ok( send_form( $t, $form ), 'visitor', $OTHER );
    is links($t)->{'Load the page again'}, $form->{url}, 'the run is still theirs, so its page is loaded again';
    $t->get_ok( $form->{url} => { Host => $form->{host} } )->status_is(200);

    ( $t, $form ) = opened( 'tenant admin', '/location-management' );
    $form->{token} = 'wrong';
    page_ok( send_form( $t, $form ), 'admin', $OTHER );
    send_form( $t, $form, Accept => 'application/json' )
      ->json_is( { error => 'This could not be matched to your session, so nothing was saved. Load the page again.' } );
};

subtest 'the sign-in page itself, open too long' => sub {
    my ( $t, $form ) = opened( 'visitor, tenant', '/auth/login' );
    $t->reset_session;
    page_ok( send_form( $t, $form ), 'sign-in', $ENDED );
    is_deeply links($t), { 'Load the page again' => '/auth/login' }, 'is loaded again';
};

subtest 'htmx gets a piece for the page it is on, and a script gets JSON' => sub {
    my ( $t, $form ) = opened( 'tenant admin', '/location-management' );
    $t->reset_session;
    send_form( $t, $form, 'HX-Request' => 'true', 'Sec-Fetch-Dest' => 'empty' )->content_type_like(qr{\Atext/html});
    $t->content_unlike( qr/<html|<h1|<script/i, 'a piece, not a page' )->element_exists('[data-refusal=session][role=alert]');
    like words($t), qr/Nothing was saved\..*Anything you typed is still on this page/, 'which says that the text is still there';
    ok $t->tx->res->dom->at(qq{a[href="$_"]}), "with the way to $_" for '/auth/login?return_to=' . url_escape( $form->{url} ), $form->{url};
    $t->content_unlike( qr/$MARK/, 'and nothing of what was sent' )->header_is( 'Set-Cookie' => undef );

    send_form( $t, $form, 'HX-Request' => 'true', 'HX-Boosted' => 'true' )->text_is( 'main h1' => 'Nothing was saved', 'a boosted form gets the page' );

    for my $headers ( { Accept => 'application/json' }, { 'X-Requested-With' => 'XMLHttpRequest' }, { 'Sec-Fetch-Dest' => 'empty' },
        { 'HX-Request' => 'true', Accept => 'application/json' } ) {
        send_form( $t, $form, %$headers )->content_type_like( qr{\Aapplication/json}, join ' ', %$headers )
          ->json_is( { error => 'Your session has ended, so nothing was saved. Load the page again.' } )->header_is( 'Set-Cookie' => undef );
    }
    $t->post_ok( '/admin/dashboard/send_bulk_message' => { Host => $form->{host} } => json => { subject => $MARK } )->status_is(403)
      ->json_like( '/error' => qr/nothing was saved/ )->content_unlike(qr/$MARK/);
};

subtest 'it is no way to somewhere else' => sub {
    my ( $t, $form ) = opened( 'visitor, platform', '/tenant-signup' );
    $t->reset_session;
    my $own = "http://$form->{host}";
    for my $headers (
        { Origin => "http://$MARK.example", Referer => "http://$MARK.example/a" },
        { Origin => "http://$MARK.example" },
        { Origin => 'null', Referer => undef },
        { Origin => undef, Referer => undef },
        { Origin => undef, Referer => "http://$MARK.example/$form->{host}" },
    ) {
        my $what = join ' ', map { "$_ " . ( $headers->{$_} // 'none' ) } sort keys %$headers;
        page_ok( send_form( $t, $form, %$headers ), $what, $STRANGE );
        is_deeply links($t), { 'Go to your home page' => '/' }, 'only the way home is left';
    }
    for my $referrer ( "$own//$MARK.example/a", "$own/\\$MARK.example", "$own/%2f$MARK.example", "$own/%5c$MARK.example" ) {
        page_ok( send_form( $t, $form, Referer => $referrer ), $referrer, $ENDED );
        is_deeply links($t), { 'Go to your home page' => '/' }, 'that is no page of this site';
    }
    send_form( $t, $form, Referer => qq{$own/terms?a="><script>alert(1)</script>} )->content_unlike( qr/<script>alert|"><script/, 'an address is written as text' );
};

done_testing;
