#!/usr/bin/env perl
# ABOUTME: The tenants' own pages that the server keeps once read are bounded by the length of their texts, 500,000 characters in all.
# ABOUTME: The oldest goes first, a refused page counts like any other, and one longer than all of it is never kept.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use utf8;
use lib qw(lib t/lib);

use CommonMark;
use Mojo::File qw(path);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Helpers qw(import_all_workflows);
use Test::Registry::Mojo;
use Registry::DAO::Tenant;
use Registry::Theme;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $PAGE   = 'location-management/location-details';
my $tenant = Registry::DAO::Tenant->provision( $dao->db, { name => 'Clayhouse', slug => 'clayhouse', users => [] } );
my $db     = $dao->connect_schema('clayhouse')->db;
my $admin  = $db->insert( 'users', { username => 'admin_kept', user_type => 'admin' }, { returning => 'id' } )->hash->{id};
$db->insert( 'theme_settings', { only_row => 1, version => 1, is_own => 1 }, { on_conflict => [ only_row => { is_own => 1 } ] } );

my $t   = Test::Registry::Mojo->new('Registry');
my $app = $t->app;
$t->ua->on( start => sub ( $, $tx ) { $tx->req->headers->host('clayhouse.localhost') } );
{
    my $routes = $app->routes;
    my $before = $routes->children->@*;
    $routes->get('/page-probe')->to( cb => sub ($c) { $c->render( handler => 'page', template => $PAGE, action => '/sent', step_data => { time_zones => ['UTC'] } ) } );

    # Ahead of the /:workflow catch-alls.
    unshift $routes->children->@*, splice $routes->children->@*, $before;
}

# A plugin that has kept nothing yet, and no page.
my sub start_again () {
    $db->query('DELETE FROM theme_pages');
    my $theme = Registry::Theme->version(1);
    $theme->page($PAGE);    # the shipped one, so that it is not read among those that are counted
    $app->plugin( 'Registry::Plugin::Pages' => { theme => $theme } );
    return;
}

# The shipped page with these words and as many more as make it $length characters. One is of three bytes, because
# characters count.
my $SHIPPED = path("themes/1/pages/$PAGE.md")->slurp('UTF-8');
my sub text_of ( $words, $length = 100_000 ) {
    my $text = $SHIPPED =~ s/\n\n/\n\n$words €\n\n/r . "\n";
    my $more = $length - length $text;
    return $text . substr( ( 'word ' x 19 . "end\n\n" ) x ( 1 + $more / 100 ), 0, $more );
}
my sub spoilt ($text) { return $text =~ s/^text-input city/text-input town/mr }

# Into the table without a check, because no save stores a page that is refused.
my sub plant ($source) {
    return $db->insert( 'theme_pages', { page => $PAGE, source => $source, base_version => 1, saved_by => $admin }, { returning => 'id' } )->hash->{id};
}

# The revision that a request is shown when this one is the newest, or undef for the shipped page.
my sub shown ($id) {
    $db->query( 'UPDATE theme_pages SET saved_at = clock_timestamp() WHERE id = ?', $id );
    my $c = $app->build_controller;
    $c->req->headers->host('clayhouse.localhost');
    return $c->page_for($PAGE)->{revision};
}

# How often each text is read while $code runs, counted where the page reader hands it to CommonMark, which reads it still.
my sub times_read ($code) {
    my $parse = CommonMark->can('parse_document');
    my %read;
    {
        no warnings 'redefine';
        local *CommonMark::parse_document = sub ( $class, $source, @more ) { $read{ $source =~ s/\n\n\z//r }++; return $class->$parse( $source, @more ) };
        $code->();
    }
    return \%read;
}

# How many texts are read when a request asks for this revision, which it is shown.
my sub reads ($id) {
    my $read = times_read( sub { is shown($id), $id, 'the one asked for is shown' } );
    return scalar keys %$read;
}

# What the application logs as errors while $code runs, which are then not on stderr.
my sub errors_logged ($code) {
    my @logged;
    my $log         = $app->log;
    my @subscribers = $log->subscribers('message')->@*;
    local $ENV{LOG_LEVEL} = 'error';
    my $level = $log->level;
    $log->level('error');
    $log->unsubscribe('message');
    $log->on( message => sub ( $, $, @lines ) { push @logged, "@lines" } );
    $code->();
    $log->unsubscribe('message');
    $log->on( message => $_ ) for @subscribers;
    $log->level($level);
    return \@logged;
}

subtest 'the oldest goes first by size' => sub {
    start_again();
    my @ids = map { plant( text_of("Page $_") ) } 1 .. 6;
    is_deeply [ map { reads($_) } @ids[ 0 .. 4 ] ], [ (1) x 5 ], 'five of 100,000 characters are read';
    is_deeply [ map { reads($_) } @ids[ 0 .. 4 ] ], [ (0) x 5 ], 'and all kept';
    is reads( $ids[5] ), 1, 'a sixth is read';
    is_deeply [ map { reads($_) } @ids[ 1 .. 5 ] ], [ (0) x 5 ], 'and kept with the four before it';
    is reads( $ids[0] ), 1, 'the oldest is not';
    is reads( $ids[1] ), 1, 'which now took the place of the second';

    my $double = plant( text_of( 'Refused', 200_000 ) );
    is scalar errors_logged( sub { is shown($double), undef, 'one of 200,000 characters is refused' } )->@*, 1, 'and logged';
    is_deeply [ map { reads($_) } @ids[ 5, 0, 1 ] ], [ (0) x 3 ], 'three stay beside it';
    is reads( $ids[4] ), 1, 'and it took the place of two';

    start_again();
    @ids    = map { plant( text_of("Page $_") ) } 1 .. 5;
    $double = plant( text_of( 'Refused', 200_000 ) );
    errors_logged( sub { shown($double) } );
    reads($_) for @ids;
    is_deeply [ map { reads($_) } @ids ], [ (0) x 5 ], 'once it has gone, there is room for five again';
};

subtest 'a page longer than all of it is read and not kept' => sub {
    start_again();
    my @ids = map { plant( text_of("Page $_") ) } 1 .. 5;
    reads($_) for @ids;

    # A revision never changes, so one that is asked for after its text was changed in the table shows whether it was kept.
    my sub is_kept ($length) {
        my $id     = plant( text_of( 'Long', $length ) );
        my $logged = errors_logged( sub { is shown($id), undef, "one of $length characters cannot be shown" } );
        like $logged->[0], qr/too long/, 'it was read, and the log says why';
        $db->update( 'theme_pages', { source => text_of('Short now') }, { id => $id } );
        return !defined shown($id);
    }
    my $long = plant( text_of( 'Long', 500_001 ) );
    errors_logged( sub { shown($long) for 1 .. 3 } );
    is_deeply [ map { reads($_) } @ids ], [ (0) x 5 ], 'those kept before stay';
    ok !is_kept(500_001), 'it is not kept';
    ok is_kept(500_000), 'one of just that length is kept';
    is reads( $ids[4] ), 1, 'in the place of all others';
};

subtest 'the long pages of others leave a short one kept' => sub {
    start_again();
    my $short = plant( text_of( 'Short', 5_000 ) );
    is reads($short), 1, 'it is read, before all others';

    # Three tenants with 200,000 characters each, seen in turn.
    my %long;
    for my $slug (qw( tall wide deep )) {
        Registry::DAO::Tenant->provision( $dao->db, { name => ucfirst $slug, slug => $slug, users => [] } );
        my $their = $dao->connect_schema($slug)->db;
        $their->query('UPDATE theme_settings SET is_own = true');
        $long{$slug} = { db => $their, ids => [ map { $their->insert( 'theme_pages', { page => $PAGE, source => text_of("$slug $_"), base_version => 1, saved_by => $admin }, { returning => 'id' } )->hash->{id} } 1, 2 ] };
    }
    for my $id ( 0, 1, 0, 1 ) {
        for my $slug ( sort keys %long ) {
            $long{$slug}{db}->query( 'UPDATE theme_pages SET saved_at = clock_timestamp() WHERE id = ?', $long{$slug}{ids}[$id] );
            my $c = $app->build_controller;
            $c->req->headers->host("$slug.localhost");
            is $c->page_for($PAGE)->{revision}, $long{$slug}{ids}[$id], "$slug sees its own";
        }
    }
    is reads($short), 0, 'the short one is still kept';
};

subtest 'a refused page is kept too' => sub {
    start_again();
    my $text = spoilt( text_of('Spoilt') );
    plant($text);
    my $read;
    my $logged = errors_logged( sub {
        $read = times_read( sub { $t->get_ok('/page-probe')->status_is(200)->content_unlike(qr/Spoilt/) for 1 .. 3 } );
    } );
    is_deeply [ values %$read ], [1], 'three requests read it once';
    is scalar @$logged, 1, 'and log one line';
    like $logged->[0], qr/line [0-9]+: .*`town`/, 'with the first error';
};

done_testing;
