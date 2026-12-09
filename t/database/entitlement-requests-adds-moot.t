#!/usr/bin/env perl
# ABOUTME: The entitlement-requests-adds-moot migration lets a request be moot (decided_at, no decided_by) in registry, tenants and tenants cloned later.
# ABOUTME: Its revert deletes moot requests and puts the three-state constraint back; verify fails where a schema lacks moot.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use App::Sqitch;
use Test::Registry::Postgres;
use Mojo::Pg;

my $change = 'entitlement-requests-adds-moot';
my $pg     = test_postgresql() or BAIL_OUT $Test::PostgreSQL::errstr;
my $sqitch = App::Sqitch->new;
$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$change^" );
my $db = Mojo::Pg->new( $pg->uri )->db;
$db->query(q{INSERT INTO registry.tenants (name, slug) VALUES ('Before', 'before')});
$db->query(q{SELECT registry.clone_schema('before')});

# Tries a request row in $schema in $state, with its foreign keys set aside and the row rolled back.
# Returns '' when the table took it, else the error.
sub request ( $schema, $state, %cols ) {
    my $names = join '', map { ", $_" } sort keys %cols;
    my $marks = join '', map { ', ?' } keys %cols;
    my $tx    = $db->begin;
    $db->query('SET LOCAL session_replication_role = replica');
    my $ok = eval {
        $db->query( qq{INSERT INTO "$schema".entitlement_requests
                (entitlement_id, kind, workflow_run_id, outcome, requested_by, state$names)
            VALUES (gen_random_uuid(), 'refund', gen_random_uuid(), '{}', gen_random_uuid(), ?$marks)},
            $state, map { $cols{$_} } sort keys %cols );
        1;
    };
    my $err = $@;
    undef $tx;    # rolls back
    return $ok ? '' : "$err";
}

like request( 'registry', 'moot', decided_at => '2026-01-01' ), qr/violates check constraint/, 'before: moot is not a state';

$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', $change );
$db->query(q{INSERT INTO registry.tenants (name, slug) VALUES ('After', 'after')});
$db->query(q{SELECT registry.clone_schema('after')});
for my $schema (qw( registry before after )) {
    is request( $schema, 'moot', decided_at => '2026-01-01' ), '', "$schema accepts a moot request with no admin";
    like request( $schema, 'moot' ), qr/entitlement_requests_decided/, "$schema refuses a moot request with no time";
    like request( $schema, 'moot', decided_at => '2026-01-01', decided_by => '00000000-0000-0000-0000-000000000001' ),
        qr/entitlement_requests_decided|violates/, "$schema refuses a moot request with an admin";
    like request( $schema, 'approved', decided_at => '2026-01-01' ), qr/entitlement_requests_decided/, "$schema still needs an admin for a decision";
    is request( $schema, 'pending' ), '', "$schema still takes a pending request";
}
$sqitch->run( 'sqitch', 'verify', '-t', $pg->uri, '--to', $change );
pass 'verify passes once every schema accepts moot';

$sqitch->run( 'sqitch', 'revert', '-y', '-t', $pg->uri, '--to', "$change^" );
like request( 'after', 'moot', decided_at => '2026-01-01' ), qr/violates check constraint/, 'after the revert moot is refused again';

undef $db;
done_testing;
