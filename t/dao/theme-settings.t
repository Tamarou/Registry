#!/usr/bin/env perl
# ABOUTME: Which version of the theme a tenant is on, and whether its theme is its own: one row at most, in its own schema.
# ABOUTME: A tenant without the row is on version 1, and a new one starts on the newest.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);

use Test::More;
use Test::Registry::DB;
use Test::Registry::MadeTheme qw( make_theme write_version );
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::ThemeSettings;
use Registry::Theme;

my $test_db  = Test::Registry::DB->new;
my $registry = $test_db->db->db;
my $SETTINGS = 'Registry::DAO::ThemeSettings';

my sub connect_to ($slug) { return Registry::DAO->new( url => $test_db->uri, schema => $slug )->db }
my sub provision  ($slug) { return Registry::DAO::Tenant->provision( $registry, { name => "\u$slug", slug => $slug, users => [] } ) }
provision($_) for qw( east west );
my %db = map { $_ => connect_to($_) } qw( registry east west );

my %MADE = make_theme( {} );    # versions 1 and 2
write_version( $MADE{namespace}, 2 );

my sub rows ($slug) { return $db{$slug}->query('SELECT version, is_own FROM theme_settings')->arrays->to_array }
my sub settings_are ( $db, $expect, $what ) {
    my $settings = $SETTINGS->of($db);
    is_deeply [ $settings->version, $settings->is_own ], $expect, $what;
}

subtest 'a tenant without the row' => sub {
    $db{east}->query('DELETE FROM theme_settings');
    settings_are( $db{east}, [ 1, 0 ], 'is on version 1, with no theme of its own' );
};

subtest 'the row is put in and changed' => sub {
    my $saved = $SETTINGS->save( $db{east}, { version => 2, is_own => 1 }, %MADE );
    is_deeply [ $saved->version, $saved->is_own ], [ 2, 1 ], 'what is saved comes back';
    settings_are( $db{east}, [ 2, 1 ], 'put in' );
    $SETTINGS->save( $db{east}, { version => 1, is_own => 0 } );
    settings_are( $db{east}, [ 1, 0 ], 'changed' );
    is_deeply rows('east'), [ [ 1, 0 ] ], 'it is still one row';
    ok !eval { $db{east}->query('INSERT INTO theme_settings (only_row, version) VALUES (false, 1)'); 1 }, 'and there cannot be a second';
    settings_are( Registry::DAO->new( url => $test_db->uri, schema => 'east' ), [ 1, 0 ], 'a Registry::DAO will do for the connection' );
};

subtest 'each tenant has its own' => sub {
    $SETTINGS->save( $db{east}, { version => 1, is_own => 1 } );
    is_deeply rows($_), [ [ 1, 0 ] ], "$_ is as it was" for qw( west registry );
};

subtest 'a fault of the caller dies' => sub {
    my $before = rows('east');
    my %fault  = (
        'an unknown key'       => [ { version => 1, is_own => 0, theme_version => 1 }, qr/have no theme_version/ ],
        'no version'           => [ { is_own  => 0 }, qr/need version/ ],
        'no is_own'            => [ { version => 1 }, qr/need is_own/ ],
        'a reference'          => [ { version => 1, is_own => [] }, qr/need is_own/ ],
        'a word for is_own'    => [ { version => 1, is_own => 'false' }, qr/is_own is 1 or 0/ ],
        map { ( "the version '$_'" => [ { version => $_, is_own => 0 }, qr/There is no version/ ] ) } 0, -1, 99, '01', 'one', '',
    );
    for my $what ( sort keys %fault ) {
        my ( $data, $says ) = $fault{$what}->@*;
        ok !eval { $SETTINGS->save( $db{east}, $data ); 1 }, "$what: it dies";
        like $@, $says, "$what: and says why";
        is_deeply rows('east'), $before, "$what: nothing is changed";
    }
};

subtest 'a new tenant starts on the newest version' => sub {

    # A later version than any that ships, for as long as its class is there.
    my $newest = Registry::Theme->newest;
    write_version( 'Registry::Theme', 1000 );
    provision('later');
    unlink grep {-f} map {"$_/Registry/Theme/V1000.pm"} @INC;
    is( Registry::Theme->newest, $newest, 'that version is gone again' );
    settings_are( connect_to('later'), [ 1000, 0 ], 'in its own schema, with no theme of its own' );
    is_deeply rows('registry'), [ [ 1, 0 ] ], q{and the platform's row is as it was};
    is_deeply $registry->query('SHOW search_path')->array, ['registry, public'], 'the connection is back on registry';

    # A schema whose name SQL has another use for.
    provision('order');
    settings_are( connect_to('order'), [ $newest, 0 ], 'so does one with a reserved word for a name' );

    # In one transaction with the rest.
    my $tx = $registry->begin;
    provision('undone');
    undef $tx;
    is $registry->query(q{SELECT to_regnamespace('undone')})->array->[0], undef, 'undone, nothing of it is left';
};

done_testing;
