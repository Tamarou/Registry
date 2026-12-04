#!/usr/bin/env perl
# ABOUTME: A full session with a queue offers the join; joining is recorded, emailed with its position and drops the cart line.
# ABOUTME: While any child waits, a freed seat is full to the public cart and the public hold, under the session's lock.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Email::Sender::Simple;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( days_from_now );
use Test::Registry::Sessions qw( make_session session_offer cart_run add_cart_line cart_at_hold );
use Test::Registry::Fork qw( forget_inherited_handles reap );
use POSIX ();
use Mojo::JSON ();
use Registry::DAO;
use Registry::DAO::Entitlement;
use Registry::DAO::Resource;
use Registry::DAO::FamilyMember;
use Registry::DAO::Notification;
use Registry::DAO::WaitlistEntry;
use Registry::DAO::WorkflowSteps::SessionCart;
use Registry::DAO::WorkflowRun;
use Registry::PriceOps::Hold;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

my $CART = 'Registry::DAO::WorkflowSteps::SessionCart';
my $QUEUE = { kind => 'queue', offer_hold_hours => 48 };

my $parent   = Test::Registry::Fixtures::create_user( $db, { username => 'wj_parent', name => 'Pat Parent', email => 'wj_parent@test.example' } );
my $public   = Test::Registry::Fixtures::create_user( $db, { username => 'wj_public' } );
my $stranger = Test::Registry::Fixtures::create_user( $db, { username => 'wj_stranger' } );
my $filler   = Test::Registry::Fixtures::create_user( $db, { username => 'wj_filler' } );
sub child ( $family, $name ) {
    Registry::DAO::FamilyMember->create( $db, { family_id => $family->id, child_name => $name, birth_date => '2016-01-01' } );
}
my ( $kid, $sib ) = ( child( $parent, 'Waiting Kid' ), child( $parent, 'Second Kid' ) );
my $public_kid   = child( $public,   'Public Kid' );
my $stranger_kid = child( $stranger, 'Stranger Kid' );

sub session (%o) { scalar make_session( $db, days => [ map { days_from_now($_) } 30 .. 32 ], capacity => 1, %o ) }

# A seat of $session taken by a paid booking; the entitlement, to end later.
sub fill ( $session, $price ) {
    return Registry::DAO::Entitlement->grant( $db, {
        holder_user_id => $filler->id, offer_version_id => $price->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', resource_id => $session->id, units => 1,
    } );
}

# $payer's cart for @kids, at its cart step: ( $run, $step ).
sub cart ( $payer, @kids ) { cart_run( $dao, $payer->id, map { $_->id } @kids ) }

sub join_line ( $run, $step, $child, $session ) {
    return $run->process( $db, $step, { action => 'join_waitlist', family_member_id => $child->id, resource_id => $session->id } );
}

sub join_line_on ( $handle, $run, $step, $child, $session ) {
    return $run->process( $handle, $step, { action => 'join_waitlist', family_member_id => $child->id, resource_id => $session->id } );
}

sub entries ( $session, $child ) {
    return $db->select( 'waitlist_entries', '*', { resource_id => $session->id, family_member_id => $child->id } )->hashes->to_array;
}

sub joined_notes ( $user = $parent ) {
    return $db->query( q{SELECT * FROM notifications WHERE user_id = ? AND type = 'waitlist_joined' ORDER BY created_at, id},
        $user->id )->expand->hashes->to_array;
}

sub shown ( $run, $step, $session ) {
    my ($child) = grep { $_->{name} eq 'Waiting Kid' } $step->prepare_template_data( $db, $run )->{children}->@*;
    my ($line)  = grep { $_->{id} eq $session->id } $child->{sessions}->@*;
    return $line;
}

# One full queue session, shared by the first subtests: capacity 1, its seat booked.
my $queue_session = session( waitlist => $QUEUE );
my $queue_price   = session_offer( $db, $queue_session, price_cents => 30000 );
my $booking       = fill( $queue_session, $queue_price );

subtest 'a full queue session records the join at position one' => sub {
    my ( $run, $step ) = cart( $parent, $kid );
    my $line = shown( $run, $step, $queue_session );
    ok $line->{full}, 'the session is full';
    ok $line->{queue}, 'and offers the join';
    is $line->{waiting}, undef, 'to a child not yet waiting';

    my $out = join_line( $run, $step, $kid, $queue_session );
    ok !$out->{errors}, 'joined' or diag explain $out;
    my @rows = entries( $queue_session, $kid )->@*;
    is scalar @rows, 1, 'one entry';
    is $rows[0]{state}, 'waiting', 'waiting';
    is $rows[0]{payer_user_id}, $parent->id, 'paid for by the signed-in payer';
    is Registry::DAO::WaitlistEntry->position( $db, $rows[0]{id} ), 1, 'at position one';
    is shown( $run, $step, $queue_session )->{waiting}, 1, 'and the cart says so';
};

subtest 'joining sends one email' => sub {
    my $notes = joined_notes();
    is scalar @$notes, 1, 'one waitlist_joined message is queued' or return;
    is $notes->[0]{metadata}{position}, 1, 'it carries the position';
    is $notes->[0]{metadata}{child_id}, $kid->id, 'and the child';

    Email::Sender::Simple->default_transport->clear_deliveries;
    Registry::DAO::Notification->find( $db, { id => $notes->[0]{id} } )->send($db);
    my @sent = Email::Sender::Simple->default_transport->deliveries;
    is scalar @sent, 1, 'one email goes out';
    is_deeply $sent[0]{successes}, ['wj_parent@test.example'], 'to the payer';
    my $body = $sent[0]{email}->as_string;
    like $body, qr/Waiting Kid/, 'it names the child';
    like $body, qr/\Q@{[ $queue_session->name ]}\E/, 'and the session';
    like $body, qr/number 1 in line/, 'and the position';
};

subtest 'joining twice is one place and one email' => sub {
    my ( $run, $step ) = cart( $parent, $kid );
    my $out = join_line( $run, $step, $kid, $queue_session );
    ok !$out->{errors}, 'the second post is not an error' or diag explain $out;
    is scalar entries( $queue_session, $kid )->@*, 1, 'still one entry';
    is scalar joined_notes()->@*, 1, 'and still one message';
};

subtest 'a child of another family cannot be joined by this payer' => sub {
    my ( $run, $step ) = cart( $parent, $kid );
    my $out = join_line( $run, $step, $stranger_kid, $queue_session );
    is $out->{errors}[0], 'Choose one of your own children', 'refused';
    is scalar entries( $queue_session, $stranger_kid )->@*, 0, 'no entry';
    is scalar joined_notes($parent)->@*, 1, 'and no message';
};

subtest 'joining drops that child\'s line for the session from the cart' => sub {
    my $s     = session( waitlist => $QUEUE, capacity => 2 );
    my $price = session_offer( $db, $s, price_cents => 30000 );
    my ( $run, $step ) = cart( $parent, $sib, $kid );
    my $added = add_cart_line( $db, $run, $step, family_member_id => $sib->id, resource_id => $s->id, choice => $price->id . '/pay' );
    ok !$added->{errors}, 'a line for the room that is left' or diag explain $added;
    fill( $s, $price );
    fill( $s, $price );
    my $out = join_line( $run, $step, $sib, $s );
    ok !$out->{errors}, 'joined once it filled' or diag explain $out;
    is_deeply Registry::DAO::WorkflowRun->find( $db, { id => $run->id } )->data->{cart_lines}, [], 'the line is gone from the cart';
    is Registry::DAO::WaitlistEntry->position( $db, entries( $s, $sib )->[0]{id} ), 1, 'and the child is in line';
};

subtest 'a session with room is not joined' => sub {
    my $s = session( waitlist => $QUEUE );
    my ( $run, $step ) = cart( $parent, $kid );
    like join_line( $run, $step, $kid, $s )->{errors}[0], qr/has room/, 'refused';
    is scalar entries( $s, $kid )->@*, 0, 'no entry';
};

subtest 'a freed seat stays full to the public while children wait' => sub {
    $booking->end( $db, 'refunded', 'dropped' );
    is $queue_session->free_units($db), 1, 'the seat is free';
    is $queue_session->free_for_public($db), 0, 'but not to the public';

    my ( $run, $step ) = cart( $public, $public_kid );
    ok( ( grep { $_->{id} eq $queue_session->id && $_->{full} } $step->prepare_template_data( $db, $run )->{children}[0]{sessions}->@* ),
        'the public cart shows it full' );
    my $price = session_offer( $db, $queue_session, price_cents => 30000 );
    like add_cart_line( $db, $run, $step, family_member_id => $public_kid->id, resource_id => $queue_session->id,
        choice => $price->id . '/pay' )->{errors}[0], qr/is full/, 'and takes no line for it';

    Registry::DAO::WaitlistEntry->find( $db, { resource_id => $queue_session->id, state => 'waiting' }, { -asc => 'id' } )->leave($db);
    is $queue_session->free_for_public($db), 1, 'once nobody waits the seat is the public\'s again';
};

subtest 'a public hold is refused while children wait' => sub {
    my $s     = session( waitlist => $QUEUE );
    my $price = session_offer( $db, $s, price_cents => 30000 );
    # The public cart is built while the seat is free and nobody waits...
    my ( $run, $hold ) = cart_at_hold( $dao, $public->id, [ $public_kid->id, $s->id, $price->id, 'pay' ] );
    # ... then a child joins the line before the cart reaches its hold.
    Registry::DAO::WaitlistEntry->join( $db,
        { resource_id => $s->id, family_member_id => $kid->id, payer_user_id => $parent->id } );

    my $out = $run->process( $db, $hold, {} );
    like $out->{errors}[0], qr/no longer has room/, 'the hold is refused';
    is $s->free_units($db), 1, 'it took nothing';
    is $db->select( 'holds', 'count(*)', { workflow_run_id => $run->id, state => 'held' } )->array->[0], 0, 'and holds nothing';
};

# A cart passes the unlocked check, then waits on the session's lock while a
# child joins the line and commits: the hold, re-asked under the lock, refuses.
subtest 'a hold waiting on the session lock is refused by a child who joins meanwhile' => sub {
    my $s     = session( waitlist => $QUEUE );
    my $price = session_offer( $db, $s, price_cents => 30000 );
    my ( $run, $hold ) = cart_at_hold( $dao, $public->id, [ $public_kid->id, $s->id, $price->id, 'pay' ] );

    my $uri = $test_db->uri;
    pipe( my $parent_reads, my $child_writes ) or die "pipe: $!";
    my $adb = Registry::DAO->new( url => $uri )->db;
    my $tx  = $adb->begin;
    Registry::DAO::Resource->locked( $adb, $s->id );
    my $holder = $adb->query('SELECT pg_backend_pid()')->array->[0];
    my $pid    = fork() // die "fork: $!";
    unless ($pid) {
        forget_inherited_handles();
        close $parent_reads;
        my $bdb = Registry::DAO->new( url => $uri )->db;
        my $out = eval { Mojo::JSON::to_json( $run->process( $bdb, $hold, {} ) ) } // Mojo::JSON::to_json( { died => "$@" } );
        print $child_writes $out;
        close $child_writes;
        POSIX::_exit(0);
    }
    close $child_writes;
    my ( $blocked, $deadline ) = ( 0, time + 30 );
    until ( $blocked || waitpid( $pid, POSIX::WNOHANG() ) || time > $deadline ) {
        select undef, undef, undef, 0.05;
        $blocked = $db->query( 'SELECT count(*) FROM pg_stat_activity WHERE ? = ANY (pg_blocking_pids(pid))', $holder )->array->[0];
    }
    ok $blocked, 'the hold waits on the session lock';
    Registry::DAO::WaitlistEntry->join( $adb,
        { resource_id => $s->id, family_member_id => $kid->id, payer_user_id => $parent->id } );
    $tx->commit;
    reap($pid);
    my $out = Mojo::JSON::from_json( do { local $/; readline $parent_reads } );
    like $out->{errors}[0], qr/no longer has room/, 'refused once the lock is its own';
    is $s->free_units($db), 1, 'and nothing is held';
};

# Two requests join one queue at once, each in its own transaction: the second
# waits for the first, so each family is told its own place.
subtest 'two families joining at once are told different places' => sub {
    my $s = session( waitlist => $QUEUE );
    my $price = session_offer( $db, $s, price_cents => 30000 );
    fill( $s, $price );
    my $uri = $test_db->uri;
    pipe( my $parent_reads, my $child_writes ) or die "pipe: $!";
    my $adb = Registry::DAO->new( url => $uri )->db;
    my $tx  = $adb->begin;
    Registry::DAO::WaitlistEntry->join_and_tell( $adb,
        { resource_id => $s->id, family_member_id => $kid->id, payer_user_id => $parent->id } );
    my $holder = $adb->query('SELECT pg_backend_pid()')->array->[0];
    my $pid    = fork() // die "fork: $!";
    unless ($pid) {
        forget_inherited_handles();
        close $parent_reads;
        my $bdb = Registry::DAO->new( url => $uri )->db;
        eval { Registry::DAO::WaitlistEntry->join_and_tell( $bdb,
            { resource_id => $s->id, family_member_id => $public_kid->id, payer_user_id => $public->id } ) };
        print $child_writes ( $@ ? "died: $@" : 'ok' );
        close $child_writes;
        POSIX::_exit(0);
    }
    close $child_writes;
    my ( $blocked, $deadline ) = ( 0, time + 30 );
    until ( $blocked || waitpid( $pid, POSIX::WNOHANG() ) || time > $deadline ) {
        select undef, undef, undef, 0.05;
        $blocked = $db->query( 'SELECT count(*) FROM pg_stat_activity WHERE ? = ANY (pg_blocking_pids(pid))', $holder )->array->[0];
    }
    ok $blocked, 'the second join waits for the first';
    $tx->commit;
    reap($pid);
    is scalar readline($parent_reads), 'ok', 'and then joins';
    my %place = map { $_->{user_id} => $_->{metadata}{position} } $db->query(
        q{SELECT user_id, metadata FROM notifications WHERE type = 'waitlist_joined' AND metadata->>'resource_id' = ?},
        $s->id )->expand->hashes->each;
    is_deeply \%place, { $parent->id => 1, $public->id => 2 }, 'one is told 1 and the other 2';
};

subtest 'joining releases that child\'s cart hold on the session' => sub {
    my $s     = session( waitlist => $QUEUE, capacity => 2 );
    my $price = session_offer( $db, $s, price_cents => 30000 );
    my ( $run, $hold ) = cart_at_hold( $dao, $parent->id, [ $kid->id, $s->id, $price->id, 'pay' ] );
    ok !$run->process( $db, $hold, {} )->{errors}, 'the cart holds its seat';
    fill( $s, $price );
    is $s->free_units($db), 0, 'the session is full';
    my $step = $dao->find( Workflow => { slug => 'session-checkout' } )->get_step( $db, { slug => 'cart' } );
    my $out  = join_line( $run, $step, $kid, $s );
    ok !$out->{errors}, 'joined' or diag explain $out;
    is $s->free_units($db), 1, 'its hold is given back at once';
    my $data = Registry::DAO::WorkflowRun->find( $db, { id => $run->id } )->data;
    ok !exists( ( $data->{cart_holds} // {} )->{ join ':', $kid->id, $s->id } ), 'and the run no longer names it';
};

# Another tab holds the run (as HoldSessionSeats does, run first) and changes
# its cart while a join waits: the join works from the cart as it is then, so
# the other tab's line survives.
subtest 'a join waits for the run and keeps what another tab wrote' => sub {
    my $s     = session( waitlist => $QUEUE, capacity => 2 );
    my $price = session_offer( $db, $s, price_cents => 30000 );
    my ( $run, $step ) = cart( $parent, $kid, $sib );
    my $added = add_cart_line( $db, $run, $step, family_member_id => $kid->id, resource_id => $s->id, choice => $price->id . '/pay' );
    ok !$added->{errors}, 'a line for the room that is left' or diag explain $added;
    fill( $s, $price );
    fill( $s, $price );
    my $other_line = { family_member_id => $sib->id, resource_id => $s->id, offer_version_id => $price->id, payment_plan_id => 'pay' };

    my $uri = $test_db->uri;
    my $adb = Registry::DAO->new( url => $uri )->db;
    my $tx  = $adb->begin;
    $adb->query( 'SELECT 1 FROM workflow_runs WHERE id = ? FOR UPDATE', $run->id );
    my $holder = $adb->query('SELECT pg_backend_pid()')->array->[0];
    my $pid    = fork() // die "fork: $!";
    unless ($pid) {
        forget_inherited_handles();
        my $bdb = Registry::DAO->new( url => $uri )->db;
        eval { join_line_on( $bdb, $run, $step, $kid, $s ) };
        POSIX::_exit( $@ ? 1 : 0 );
    }
    my ( $blocked, $deadline ) = ( 0, time + 30 );
    until ( $blocked || waitpid( $pid, POSIX::WNOHANG() ) || time > $deadline ) {
        select undef, undef, undef, 0.05;
        $blocked = $db->query( 'SELECT count(*) FROM pg_stat_activity WHERE ? = ANY (pg_blocking_pids(pid))', $holder )->array->[0];
    }
    ok $blocked, 'the join waits for the run';
    $adb->query( q{UPDATE workflow_runs SET data = data || jsonb_build_object('cart_lines',
        (data->'cart_lines') || ?::jsonb) WHERE id = ?}, Mojo::JSON::to_json( [$other_line] ), $run->id );
    $tx->commit;
    reap($pid);
    my $lines = Registry::DAO::WorkflowRun->find( $db, { id => $run->id } )->data->{cart_lines};
    is_deeply [ map { $_->{family_member_id} } @$lines ], [ $sib->id ], 'the other tab\'s line is kept; the joined child\'s is gone';
    is scalar entries( $s, $kid )->@*, 1, 'and the child is in line';
};

subtest 'only the run offered the seat may use it before the public' => sub {
    my $s     = session( waitlist => $QUEUE, capacity => 3 );
    my $price = session_offer( $db, $s, price_cents => 30000 );
    fill( $s, $price );
    my @entries = map { Registry::DAO::WaitlistEntry->join( $db,
        { resource_id => $s->id, family_member_id => $_->id, payer_user_id => $parent->id } ) } $kid, $sib;
    my ( $run, $step ) = cart( $parent, $kid );
    my $hold = Registry::PriceOps::Hold->place( $db, { resource_id => $s->id, units => 1,
        workflow_run_id => $run->id, expires_at => \"clock_timestamp() + interval '48 hours'" } );
    $entries[0]->offer( $db, $hold->id, $run->id );
    is $s->free_units($db), 1, 'a seat is free beyond the offer';
    is $s->free_for_public($db), 0, 'and not the public\'s';
    my $offered = { user_id => $parent->id, waitlist_entry_id => $entries[0]->id };
    is $CART->room( $db, $s, $offered, $run->id ), 1, 'the offered run may take it';
    my ($other) = cart( $public, $public_kid );
    is $CART->room( $db, $s, $offered, $other->id ), 0, 'another run naming the entry may not';
    is $CART->room( $db, $s, { %$offered, waitlist_entry_id => $entries[1]->id }, $run->id ), 0,
        'nor may the run name an entry that is only waiting';
};

subtest 'a session without a queue shows no join' => sub {
    my $s     = session();
    my $price = session_offer( $db, $s, price_cents => 30000 );
    fill( $s, $price );
    my ( $run, $step ) = cart( $parent, $kid );
    my $line = shown( $run, $step, $s );
    ok $line->{full}, 'it is full';
    ok !$line->{queue}, 'with no join to offer';
    like join_line( $run, $step, $kid, $s )->{errors}[0], qr/keeps no waitlist/, 'and a posted join is refused';
    is scalar entries( $s, $kid )->@*, 0, 'no entry';
};

done_testing;
