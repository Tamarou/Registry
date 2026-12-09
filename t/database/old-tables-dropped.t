#!/usr/bin/env perl
# ABOUTME: drop-old-after-school-tables removes the ten old-model tables and the waitlist position function from registry and every tenant.
# ABOUTME: A tenant provisioned after the deploy comes out without them, and the revert recreates their shapes empty everywhere.

use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use App::Sqitch;
use Test::Registry::Postgres;
use Mojo::Pg;

my $CHANGE = 'drop-old-after-school-tables';
my @TABLES = qw(
    drop_requests transfer_requests waitlist attendance_records payment_items
    enrollments session_events session_teachers sessions pricing_plans
);

my $pg = test_postgresql() or plan skip_all => $Test::PostgreSQL::errstr;
my $db = Mojo::Pg->new( $pg->uri )->db;
my $sqitch = App::Sqitch->new();

sub tenant ( $slug ) {
    $db->query( 'INSERT INTO registry.tenants (name, slug) VALUES (?, ?)', "T $slug", $slug );
    $db->query( 'SELECT registry.clone_schema(?)', $slug );
}

# The call as the schema's own code makes it: its body names `waitlist` bare, so
# a call that fails for want of search_path would pass a "gone" check wrongly.
sub position_call ( $schema ) {
    $db->query("SET search_path TO $schema, public");
    my $got = eval { $db->query('SELECT get_next_waitlist_position(gen_random_uuid())')->array->[0] };
    my $err = $@;
    $db->query('RESET search_path');
    return ( $got, $err );
}

sub present ( $schema ) {
    return [ grep { $db->query( 'SELECT to_regclass(?)', "$schema.$_" )->array->[0] } @TABLES ];
}

# One tenant exists before the deploy and holds a row in each table it can,
# so the drop is shown to take a populated schema; another is made after.
$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$CHANGE^" );
tenant('before_drop');
$db->query( q{INSERT INTO before_drop.sessions (name, slug) VALUES ('Old session', 'old-session')} );
$db->query( q{INSERT INTO before_drop.pricing_plans (plan_name) VALUES ('Old plan')} );
# A key from one tenant's old table into registry's: it is the tenant's own, so the
# deploy must save it under that tenant, not under registry, and drop both tables.
$db->query( q{ALTER TABLE before_drop.session_teachers ADD CONSTRAINT crossed_session_fkey
                  FOREIGN KEY (session_id) REFERENCES registry.sessions(id)} );
is_deeply present($_), [@TABLES], "$_ has the ten old tables before the change" for qw( registry before_drop );

$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', $CHANGE );
tenant('after_drop');

subtest 'the ten old tables are gone from every schema' => sub {
    is_deeply present($_), [], "$_ has none of them" for qw( registry before_drop after_drop );
    is $db->query( q{SELECT count(*) FROM pg_trigger t JOIN pg_proc p ON p.oid = t.tgfoid
                      WHERE p.proname IN ('pricing_plan_family_default', 'pricing_plan_terms_immutable')} )->array->[0],
        0, 'no pricing plan trigger is left';
    is $db->query( q{SELECT count(*) FROM pg_proc WHERE proname IN ('pricing_plan_family_default', 'pricing_plan_terms_immutable')} )
        ->array->[0], 0, 'nor its function in any schema';
    is $db->query( q{SELECT count(*) FROM information_schema.tables
                      WHERE table_name = 'waitlist_entries'} )->array->[0], 3,
        'the new waitlist_entries stays in all three schemas';
};

subtest 'the old waitlist position function is gone' => sub {
    for my $schema (qw( registry before_drop after_drop )) {
        my ( undef, $err ) = position_call($schema);
        like $err, qr/function get_next_waitlist_position\(uuid\) does not exist/, "calling it in $schema fails: no such function";
    }
    is $db->query( q{SELECT count(*) FROM pg_proc WHERE proname = 'get_next_waitlist_position'} )->array->[0], 0,
        'no schema holds it';
};

subtest 'revert recreates the old tables empty' => sub {
    $sqitch->run( 'sqitch', 'revert', '-t', $pg->uri, '--to', "$CHANGE^", '-y' );
    for my $schema (qw( registry before_drop after_drop )) {
        is_deeply present($schema), [@TABLES], "$schema has the ten tables again";
        is_deeply [ grep { $db->query("SELECT count(*) FROM $schema.$_")->array->[0] } @TABLES ], [],
            "and every one is empty";
        is( ( position_call($schema) )[0], 1, "$schema's position function answers again" );
    }
    is $db->query( q{SELECT count(*) FROM pg_trigger WHERE tgname IN
                       ('pricing_plans_family_default', 'pricing_plans_terms_immutable')} )->array->[0], 6,
        'both pricing plan triggers are back in registry and both tenants';
    is $db->query( q{SELECT conrelid::regclass::text FROM pg_constraint WHERE conname = 'crossed_session_fkey'} )
        ->array->[0], 'before_drop.session_teachers', 'the tenant\'s own key into registry\'s sessions is back, on its table';
    ok !$db->query( q{SELECT to_regclass('public.old_after_school_shapes') IS NOT NULL} )->array->[0],
        'and the saved shapes are cleared away';
};

done_testing;
