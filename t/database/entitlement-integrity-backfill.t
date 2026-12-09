#!/usr/bin/env perl
# ABOUTME: entitlement-integrity-guards gives a payerless child's place the payer of its payment before it adds the CHECKs.
# ABOUTME: A place it cannot fix stops the deploy with a message naming the schema and the row, not a bare CHECK violation.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use Test::Exception;
use Capture::Tiny qw( capture_stderr );
use App::Sqitch;
use Test::Registry::Postgres;
use Mojo::Pg;

my $CHANGE = 'entitlement-integrity-guards';
my $SOLO   = '00000000-0000-0000-0002-000000000001';
my $sqitch = App::Sqitch->new();

# A database at the change's parent, with a child's place under Solo for each of @$with_payment (true: it has a payment).
sub seeded ($places) {
    my $pg = test_postgresql() or die $Test::PostgreSQL::errstr;
    $sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$CHANGE^" );
    my $db      = Mojo::Pg->new( $pg->uri )->db;
    my $version = $db->query( 'SELECT id FROM registry.offer_versions WHERE offer_id = ? AND superseded_at IS NULL AND published_at IS NOT NULL', $SOLO )->array->[0];
    my $parent  = $db->query( q{INSERT INTO registry.users (username) VALUES ('bf_parent') RETURNING id} )->array->[0];
    my %ids;
    for my $name ( sort keys %$places ) {
        my $kid = $db->query( q{INSERT INTO registry.family_members (family_id, child_name, birth_date) VALUES (?, ?, '2018-01-01') RETURNING id}, $parent, $name )->array->[0];
        my $payment = $places->{$name} ? $db->query( 'INSERT INTO registry.payments (user_id) VALUES (?) RETURNING id', $parent )->array->[0] : undef;
        $ids{$name} = $db->query( q{INSERT INTO registry.entitlements (holder_family_member_id, offer_version_id, payment_plan_id, in_effect, payment_id, payment_share_cents)
            VALUES (?, ?, 'revenue_share', tstzrange(now() - interval '1 day', NULL, '[)'), ?, ?) RETURNING id},
            $kid, $version, $payment, defined $payment ? 0 : undef )->array->[0];
    }
    return ( $pg, $db, $parent, \%ids );
}

subtest 'a payer is taken from the payment' => sub {
    my ( $pg, $db, $parent, $ids ) = seeded( { paid => 1 } );
    lives_ok { $sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', $CHANGE ) } 'the change deploys';
    is $db->query( 'SELECT payer_user_id FROM registry.entitlements WHERE id = ?', $ids->{paid} )->array->[0], $parent,
        'the place now names whoever paid';
};

subtest 'a place with no payment stops the deploy, naming it' => sub {
    my ( $pg, $db, undef, $ids ) = seeded( { paid => 1, unpaid => 0 } );
    my $err = capture_stderr {
        dies_ok { $sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', $CHANGE ) } 'the deploy fails';
    };
    like $err, qr/schema registry has entitlements with no payer/, 'naming the schema';
    like $err, qr/\Q$ids->{unpaid}\E/, 'and the row';
    unlike $err, qr/\Q$ids->{paid}\E/, 'but not the one it could fix';
    unlike $err, qr/is violated by some row/, 'not the bare CHECK message';
};

done_testing;
