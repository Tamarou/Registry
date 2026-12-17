#!/usr/bin/env perl
# ABOUTME: tenant-message-reach adds registry.tenants.message_reach, NULL (the default) for every existing tenant, held to three values.
# ABOUTME: Verify fails on a tenant holding any other value; revert drops the column from registry and every tenant's copy.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use App::Sqitch;
use Capture::Tiny qw( capture );
use Test::Registry::Postgres;
use Mojo::Pg;
use experimental 'signatures';

my $CHANGE = 'tenant-message-reach';
my $sqitch = App::Sqitch->new();

my $pg = test_postgresql() or BAIL_OUT $Test::PostgreSQL::errstr;
$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$CHANGE^" );
my $db = Mojo::Pg->new( $pg->uri )->db;

sub tenant ($slug) {
    $db->query( q{INSERT INTO registry.tenants (name, slug) VALUES (?, ?)}, "Tenant $slug", $slug );
    $db->query( q{SELECT registry.clone_schema(?)}, $slug );
}
sub has_column ($schema) {
    $db->query( q{SELECT count(*) FROM information_schema.columns
                   WHERE table_schema = ? AND table_name = 'tenants' AND column_name = 'message_reach'}, $schema )->array->[0];
}
sub refused ( $sql, @bind ) {
    my $tx = $db->begin;
    my $ok = eval { $db->query( $sql, @bind ); 1 };
    undef $tx;
    return !$ok;
}

tenant('before_reach');
$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', $CHANGE );

subtest 'every existing tenant starts on the default' => sub {
    ok has_column('registry'), 'registry.tenants has message_reach';
    is $db->query(q{SELECT count(*) FROM registry.tenants WHERE message_reach IS NOT NULL})->array->[0], 0,
        'no tenant holds a value, so each reads the default';
};

subtest 'the column holds only the three reaches' => sub {
    for my $reach (qw( payers attendees payers_and_attendees )) {
        ok !refused( q{UPDATE registry.tenants SET message_reach = ? WHERE slug = 'before_reach'}, $reach ), "$reach is stored";
    }
    ok refused(q{UPDATE registry.tenants SET message_reach = 'everyone' WHERE slug = 'before_reach'}), 'any other value is refused';
    $db->query(q{UPDATE registry.tenants SET message_reach = NULL WHERE slug = 'before_reach'});
};

subtest 'verify checks the data' => sub {
    my ( undef, undef, $ok ) = capture { eval { $sqitch->run( 'sqitch', 'verify', '-t', $pg->uri, '--from', $CHANGE, '--to', $CHANGE ); 1 } };
    ok $ok, 'verify passes on a clean deploy';

    # A value the CHECK would refuse, slipped in with the CHECK set aside.
    my $tx = $db->begin;
    $db->query(q{ALTER TABLE registry.tenants DROP CONSTRAINT tenants_message_reach_known});
    $db->query(q{UPDATE registry.tenants SET message_reach = 'everyone' WHERE slug = 'before_reach'});
    $db->query(q{ALTER TABLE registry.tenants ADD CONSTRAINT tenants_message_reach_known
                 CHECK (message_reach IS NULL OR message_reach IN ('payers', 'attendees', 'payers_and_attendees')) NOT VALID});
    $tx->commit;
    my ( $out, $err, $passed ) = capture { eval { $sqitch->run( 'sqitch', 'verify', '-t', $pg->uri, '--from', $CHANGE, '--to', $CHANGE ); 1 } };
    ok !$passed, 'verify fails on a tenant holding another value';
    like "$out$err", qr/before_reach \(everyone\)/, 'naming what is wrong';

    $tx = $db->begin;
    $db->query(q{UPDATE registry.tenants SET message_reach = NULL WHERE slug = 'before_reach'});
    $db->query(q{ALTER TABLE registry.tenants VALIDATE CONSTRAINT tenants_message_reach_known});
    $tx->commit;
};

subtest 'revert drops the column everywhere' => sub {
    tenant('after_reach');
    ok has_column('after_reach'), "a tenant cloned after deploy holds the column in its copy of tenants";
    $sqitch->run( 'sqitch', 'revert', '-t', $pg->uri, '--to', "$CHANGE^", '-y' );
    ok !has_column($_), "$_ has no message_reach" for qw( registry before_reach after_reach );
};

done_testing;
