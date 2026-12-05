#!/usr/bin/env perl
# ABOUTME: retire-registry-storefront-session deletes registry's tiny-art-empire project and its registration event, and strips the unused keys from registry's program types.
# ABOUTME: A tenant's own project of that slug, the online location and a booked event are left alone; the revert puts registry's rows and keys back.

use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use App::Sqitch;
use Test::PostgreSQL;
use Mojo::Pg;
use File::Spec;

my $CHANGE = 'retire-registry-storefront-session';
my $pg = Test::PostgreSQL->new( pg_config => "max_locks_per_transaction = 256\n" )
    or plan skip_all => $Test::PostgreSQL::errstr;
my $db     = Mojo::Pg->new( $pg->uri )->db;
my $sqitch = App::Sqitch->new();

# project, registration event, online location, other project, program types still holding enrollment_rules
sub counts ( $schema ) {
    return $db->query( qq{
        SELECT (SELECT count(*) FROM $schema.projects  WHERE slug = 'tiny-art-empire'),
               (SELECT count(*) FROM $schema.events    WHERE event_type = 'registration'),
               (SELECT count(*) FROM $schema.locations WHERE slug = 'online'),
               (SELECT count(*) FROM $schema.projects  WHERE slug = 'other'),
               (SELECT count(*) FROM $schema.program_types
                 WHERE jsonb_exists_any(config, ARRAY['enrollment_rules', 'default_price']))
    } )->array;
}

$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$CHANGE^" );
# A tenant cloned before the change with its own project of the same slug, and one that must stay.
$db->query( 'INSERT INTO registry.tenants (name, slug) VALUES (?, ?)', 'Old clone', 'old_clone' );
$db->query( q{SELECT registry.clone_schema('old_clone')} );
$db->query( q{INSERT INTO old_clone.projects (name, slug) VALUES ('Tiny Art Empire', 'tiny-art-empire'), ('Other', 'other')} );
$db->query( q{INSERT INTO registry.projects (name, slug) VALUES ('Other', 'other')} );
is_deeply counts('registry'), [ 1, 1, 1, 1, 2 ], 'before: registry holds the storefront project, event, location and the old keys';
is_deeply [ counts('old_clone')->@[ 0, 3 ] ], [ 1, 1 ], 'before: the tenant holds its own tiny-art-empire project';

$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', $CHANGE );
subtest 'deploy deletes registry\'s storefront rows and strips the keys, and nothing else' => sub {
    is_deeply counts('registry'), [ 0, 0, 1, 1, 0 ], 'registry: project, event and keys gone; the online location and other project stay';
    is_deeply [ counts('old_clone')->@[ 0, 3 ] ], [ 1, 1 ], 'a tenant keeps its own tiny-art-empire project';
    ok $db->query(q{SELECT count(*) FROM registry.users WHERE username = 'system'})->array->[0], 'the system user stays';
};

$sqitch->run( 'sqitch', 'revert', '-t', $pg->uri, '--to', "$CHANGE^", '-y' );
subtest 'revert restores registry\'s project, event and keys' => sub {
    is_deeply counts('registry'), [ 1, 1, 1, 1, 2 ], 'registry has them again';
    is_deeply [ counts('old_clone')->@[ 0, 3 ] ], [ 1, 1 ], 'the tenant is as it was';
    is $db->query(q{SELECT config->'enrollment_rules'->>'same_session_for_siblings' FROM registry.program_types WHERE slug = 'afterschool'})->array->[0],
        'true', 'afterschool has its seeded rule back';
};

# A booking that points at the storefront event stops the deploy; nothing is cascaded away.
subtest 'a resource on the storefront event fails the deploy and leaves everything' => sub {
    my $to = Test::PostgreSQL->new or return fail $Test::PostgreSQL::errstr;
    my $d  = Mojo::Pg->new( $to->uri )->db;
    $sqitch->run( 'sqitch', 'deploy', '-t', $to->uri, '--to', "$CHANGE^" );
    $d->query( q{INSERT INTO registry.resources (name, kind, capacity, event_id)
                 SELECT 'held', 'finite', 5, id FROM registry.events WHERE event_type = 'registration'} );
    my $deploy = File::Spec->rel2abs("sql/deploy/$CHANGE.sql");
    my $out = `psql -v ON_ERROR_STOP=1 "${\ $to->uri}" -f "$deploy" 2>&1`;
    isnt $? >> 8, 0, 'the deploy script fails';
    like $out, qr/violates foreign key constraint/, 'on the key from the resource';
    is $d->query(q{SELECT count(*) FROM registry.events WHERE event_type = 'registration'})->array->[0], 1, 'the event is still there';
    is $d->query(q{SELECT count(*) FROM registry.resources WHERE name = 'held'})->array->[0], 1, 'and so is the resource';
    is $d->query(q{SELECT count(*) FROM registry.projects WHERE slug = 'tiny-art-empire'})->array->[0], 1, 'and the project';
    $d->disconnect;
};

done_testing;
