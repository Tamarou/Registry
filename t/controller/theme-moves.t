#!/usr/bin/env perl
# ABOUTME: A tenant that leaves for an install of its own takes its pages along: the theme_ tables of its schema, and nothing else (ADR 009).
# ABOUTME: There they are the platform's, and are shown, though nobody there has the id of who saved them.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);

use Mojo::File qw(path);
use Test::More;
use Test::Registry::Async qw(settle);
use Test::Registry::DB;
use Test::Registry::Helpers qw( import_all_workflows join_tenant );
use Test::Registry::Mojo;
use Registry::DAO::Tenant;
use Registry::DAO::ThemePage;
use Registry::DAO::ThemeSettings;
use Registry::DAO::User;

my $DETAILS = 'location-management/location-details';
my $SOURCE  = path("themes/1/pages/$DETAILS.md")->slurp('UTF-8') =~ s/\n\n/\n\nWords that moved\n\n/r;

# The install that the tenant leaves.
my $old_db = Test::Registry::DB->new;
my $old    = $old_db->db;
my $tenant = Registry::DAO::Tenant->provision( $old->db, { name => 'Clayhouse', slug => 'clayhouse', users => [] } );
my $saver  = Registry::DAO::User->create( $old->db, { username => 'saver', name => 'Saver Person', email => 'saver@moves.test', user_type => 'parent' } );
$tenant->add_user( $old->db, $saver, 0, 'admin' );
my $from = $old->connect_schema('clayhouse')->db;
my @saved;
for my $source ( "An earlier one\n\n$SOURCE", $SOURCE ) {
    my %page = ( page => $DETAILS, source => $source, base_version => 1, saved_by => $saver->id, opened => @saved ? $saved[-1]->id : undef );
    push @saved, settle( Registry::DAO::ThemePage->save_p( $from, \%page ) )->{page};
}
Registry::DAO::ThemeSettings->save( $from, { version => 1, is_own => 1 } );

# Its own install, where it is the platform.
my $new_db = Test::Registry::DB->new;
my $new    = $new_db->db;
my $to     = $new->db;
import_all_workflows($new);
my $admin = Registry::DAO::User->create( $to, { username => 'owner', name => 'Owner Person', email => 'owner@moves.test', user_type => 'parent' } );
join_tenant( $new, $admin, 'admin' );

$ENV{DB_URL} = $new_db->uri;
my $t = Test::Registry::Mojo->new('Registry');
$t->ua->max_redirects(5);
{
    my $routes = $t->app->routes;
    my $before = $routes->children->@*;
    $routes->get('/sign-in-probe')->to( cb => sub ($c) {
        $c->session( user_id => $admin->id );
        $c->render( text => 'signed in' );
    } );

    # Ahead of the /:workflow catch-alls.
    unshift $routes->children->@*, splice $routes->children->@*, $before;
}
my sub open_form () {
    $t->post_ok( '/location-management' => form => { action => 'new' } )->status_is(200);
    return $t->element_exists( 'form[action*="/location-details"]', 'the location form is open' );
}

subtest 'own pages are shown on an install of their own' => sub {
    $t->get_ok('/sign-in-probe')->status_is(200);
    open_form()->content_unlike( qr/Words that moved/, 'before the move it is the shipped one' );

    # Every table that is there, so that one added later is moved too.
    my $tables = $from->query(q{SELECT tablename FROM pg_tables WHERE schemaname = 'clayhouse' AND tablename LIKE 'theme\_%' ORDER BY 1})->arrays->flatten->to_array;
    cmp_ok scalar @$tables, '>=', 2, "the tables are there: @$tables";
    for my $table (@$tables) {
        $to->query("DELETE FROM registry.$table");
        $to->insert( "registry.$table", $_ ) for $from->query("SELECT * FROM clayhouse.$table")->hashes->each;
    }
    open_form()->content_like( qr/Words that moved/, 'after it, it is the own one' );
};

subtest 'the one who saved it need not be there' => sub {
    is $to->query( 'SELECT count(*) FROM registry.users WHERE id = ?', $saver->id )->array->[0], 0, 'nobody there has that id';
    my $revisions = Registry::DAO::ThemePage->revisions( $to, $DETAILS );
    is_deeply [ map { [ $_->id, $_->saved_by, $_->saved_at ] } @$revisions ], [ map { [ $_->id, $saver->id, $_->saved_at ] } reverse @saved ],
        'the revisions are all there, in order, with who saved them and when';
    open_form()->content_like( qr/Words that moved/, 'and the page is shown' );
};

done_testing;
