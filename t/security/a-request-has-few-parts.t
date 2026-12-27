#!/usr/bin/env perl
# ABOUTME: A request made of a great many small parts is refused before anything reads it, at any address and without
# ABOUTME: a sign-in: reading it would hold the one server process for seconds and fill its memory. A large text is not such a one.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Mojo;
use Test::Registry::DB;

my $tdb = Test::Registry::DB->new;
$ENV{DB_URL} = $tdb->uri;
my $t = Test::Mojo->new('Registry');
$t->app->log->level('fatal');
$t->get_ok('/health')->status_is(200);

my $MOST = 10_000;
my $FORM = 'application/x-www-form-urlencoded';
my $JSON = 'application/json';

# Posts $body and gives the status and the processor time it took, the client's included.
my sub sent ( $path, $type, $body ) {
    my @before = times;
    $t->post_ok( $path => { $type ? ( 'Content-Type' => $type ) : () } => $body );
    my @after = times;
    return ( $t->tx->res->code, $after[0] + $after[1] - $before[0] - $before[1] );
}

subtest 'a great many small parts are refused at once' => sub {
    my $n    = 5_000_000;
    my %body = (
        'fields with no value' => 'a&' x ( $n / 2 ),
        'empty fields'         => '&' x $n,
        'lists'                => '[' . '[],' x ( $n / 3 ) . '1]',
        'objects'              => '[' . '{},' x ( $n / 3 ) . '1]',
        'numbers'              => '[' . '1,' x ( $n / 2 ) . '1]',
        'lists in lists'       => '[' x $n,
    );
    for my $what ( sort keys %body ) {
        for my $to ( [ '/auth/login', $FORM ], [ '/auth/webauthn/auth/complete', $JSON ], [ '/mcp', undef ], [ '/no/such/page', 'text/plain' ] ) {
            my ( $path, $type ) = @$to;
            my ( $status, $time ) = sent( $path, $type, $body{$what} );
            is $status, 413, "$what, to $path";
            # Reading the first of these took 5 seconds.
            cmp_ok $time, '<', 1, '... and nothing read them';
        }
    }
};

subtest 'events are not read from a request' => sub {
    # Mojolicious reads a body of this type event by event, before any of our code. Nothing here takes events.
    my $body = "a\n\n" x 1_000_000;
    for my $path (qw( /health /auth/login )) {
        my ( undef, $plain )  = sent( $path, 'text/plain',        $body );
        my ( undef, $events ) = sent( $path, 'text/event-stream', $body );
        # Reading them took over a second for each million.
        cmp_ok $events, '<', $plain + 0.5, "$path: it costs what any text of its size does";

        my sub form ($type) { return "--b\r\nContent-Disposition: form-data; name=\"a\"\r\nContent-Type: $type\r\n\r\n$body\r\n--b--\r\n" }
        ( undef, $plain )  = sent( $path, 'multipart/form-data; boundary=b', form('text/plain') );
        ( undef, $events ) = sent( $path, 'multipart/form-data; boundary=b', form('text/event-stream') );
        cmp_ok $events, '<', $plain + 0.5, '... and so in a part of a form';
        my $nested = "--c\r\nContent-Type: multipart/mixed; boundary=b\r\n\r\n" . form('text/event-stream') . "\r\n--c--\r\n";
        ( undef, $events ) = sent( $path, 'multipart/form-data; boundary=c', $nested );
        cmp_ok $events, '<', $plain + 0.5, '... and in a part of a part';
    }
};

subtest 'the limit is where it says' => sub {
    my ($at)   = sent( '/auth/magic/request', $FORM, join '&', 'email=nobody@example.test', ('a=b') x $MOST );
    my ($over) = sent( '/auth/magic/request', $FORM, join '&', 'email=nobody@example.test', ('a=b') x ( $MOST + 1 ) );
    is $at,   403, 'a form of so many fields is read, and its missing token refused';
    is $over, 413, 'one more is not';
    $t->content_like( qr/too many parts/, 'and the answer says why' );
};

subtest 'a large text and a file pass' => sub {
    my $text = "a long text, with [brackets] & {braces}\n" x 20_000;
    $t->post_ok( '/auth/magic/request' => form => { email => 'nobody@example.test', text => $text } )
      ->status_is( 403, 'a text in a form, as a browser encodes it' );
    $t->post_ok( '/auth/magic/request' => form => { email => 'nobody@example.test', file => { content => $text, filename => 'a.svg' } } )
      ->status_is( 403, 'and as a file' );
};

done_testing;
