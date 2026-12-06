#!/usr/bin/env perl
# ABOUTME: Tests the studio signup waitlist: join, offers oldest first, lapse, decline, pass on, accept, and the race for the last place.
# ABOUTME: Entries belong to people known only by email; child waitlists stay apart; each email is sent to the bare address.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Exception;
use Digest::SHA qw( sha256_hex );
use MIME::QuotedPrint qw( decode_qp );
use Mojo::Log;
use POSIX ();
use Email::Sender::Simple;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Fork qw( forget_inherited_handles reap );
use Test::Registry::Helpers qw( days_from_now );
use Test::Registry::Metering qw( signups_at );
use Test::Registry::Sessions qw( make_session );
use Registry::DAO;
use Registry::DAO::FamilyMember;
use Registry::DAO::MeteringEvent;
use Registry::DAO::Resource;
use Registry::DAO::Tenant;
use Registry::DAO::WaitlistEntry;
use Registry::Job::SendNotifications;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
my $WAIT    = 'Registry::DAO::WaitlistEntry';
my $METER   = 'Registry::DAO::MeteringEvent';
my $log     = Mojo::Log->new( level => 'fatal' );
my $signup_id = Registry::DAO::Resource->find( $db, { name => 'new studio signup' } )->id;

sub person ($n) { { resource_id => $signup_id, name => "Person $n", email => "p$n\@wait.test", studio_name => "Studio $n" } }
sub join_signup ($p) { $WAIT->join_signup( $db, $p ) }
sub remaining () { $METER->remaining( $db, undef, 'new studio signup', {} ) }
sub state_of ($e)     { $db->query( 'SELECT state FROM waitlist_entries WHERE id = ?', $e->id )->array->[0] }
sub place_day_of ($e) { $db->query( 'SELECT place_day::text FROM waitlist_entries WHERE id = ?', $e->id )->array->[0] }
sub fill_today () { signups_at( $db, 'now', 10 ) }
# The operator sets today's limit so that $n places are free.
sub open_places ($n) {
    my $a = $METER->allowance( $db, undef, 'new studio signup', {} );
    Registry::DAO::Resource->set_limit_units( $db, $signup_id, 'tenant_signups', $a->{used} + $n );
}
sub expire_offer ($e) { $db->query( q{UPDATE waitlist_entries SET offer_expires_at = now() - interval '1 minute' WHERE id = ?}, $e->id ) }
# The mail the drainer sends now: ( subject, to, decoded body ) of each.
sub drain () {
    Email::Sender::Simple->default_transport->clear_deliveries;
    Registry::Job::SendNotifications->send_for_tenant( $dao, 'registry', $log );
    return map { { subject => $_->{email}->get_header('Subject'), to => $_->{successes}[0],
                   body => decode_qp( $_->{email}->as_string ) } } Email::Sender::Simple->default_transport->deliveries;
}
sub mail_to ($n) { ( grep { $_->{to} eq "p$n\@wait.test" } drain() )[-1] }

my @w;
subtest 'joining queues the email to the bare address, once per person' => sub {
    $w[1] = join_signup( person(1) );
    isa_ok $w[1], $WAIT, 'the entry';
    is $w[1]->state, 'waiting', 'waiting';
    is $w[1]->email, 'p1@wait.test', 'its fields are readable';
    is $w[1]->studio_name, 'Studio 1', 'with the studio name';
    is $w[1]->family_member_id, undef, 'no child';
    my $mail = mail_to(1);
    ok $mail, 'the joined email is sent' or return;
    like $mail->{subject}, qr/waitlist/i, 'about the waitlist';
    like $mail->{body}, qr/Person 1/, 'to the person by name';
    unlike $mail->{body}, qr/child|session|payer/i, 'with no child, session or payer wording';
    is join_signup( person(1) ), undef, 'the same email waits once';
    is join_signup( { %{ person(1) }, email => 'P1@Wait.test' } ), undef, 'whatever its case';
    throws_ok { join_signup( { %{ person(9) }, email => "a\@b.test\r\nBcc: x\@y.test" } ) } qr/plain address/, 'a header injection is refused';
    is $db->query( q{SELECT count(*) FROM waitlist_entries WHERE email LIKE 'p9%'} )->array->[0], 0, 'and leaves no entry';
    push @w, map { join_signup( person($_) ) } 2, 3;
    throws_ok { $WAIT->join_signup( $db, { %{ person(8) }, resource_id => Registry::DAO::Resource->find( $db, { name => 'email sending' } )->id } ) } qr/no signup waitlist/,
        'a resource with no waitlist limit takes no one';
};

subtest 'a name, address and studio name lose their surrounding whitespace' => sub {
    my $e = join_signup( { resource_id => $signup_id, name => " Tess\t", email => "  tess\@wait.test \n", studio_name => '  Tess Tiles ' } );
    is $e->email, 'tess@wait.test', 'the address is stored trimmed';
    is $e->name, 'Tess', 'and the name';
    is $e->studio_name, 'Tess Tiles', 'and the studio name';
    is join_signup( { resource_id => $signup_id, name => 'Tess', email => 'TESS@wait.test ', studio_name => 'x' } ), undef,
        'a padded repeat is still the same person waiting';
    throws_ok { join_signup( { resource_id => $signup_id, name => '   ', email => 'e@wait.test', studio_name => 'x' } ) } qr/is needed/,
        'a name of only whitespace is no name';
    $db->query( q{DELETE FROM waitlist_entries WHERE email = 'tess@wait.test'} );
};

subtest 'waiting first, oldest first' => sub {
    fill_today();
    is_deeply $WAIT->offer_signup_places( $db, $signup_id ), [], 'nothing is offered while today is full';
    open_places(2);
    is_deeply $WAIT->offer_signup_places( $db, $signup_id ), [ map { $_->id } @w[ 1, 2 ] ], 'the two oldest are offered';
    is remaining(), 0, 'offered places count as taken';
    is state_of( $w[3] ), 'waiting', 'the third still waits';
    my $e = $WAIT->find( $db, { id => $w[1]->id }, 'id' );
    is $e->place_day, $METER->place_day( $db, 'new studio signup' ), 'the place is today\'s';
    is $db->query( q{SELECT offer_expires_at - offered_at = interval '48 hours' FROM waitlist_entries WHERE id = ?}, $e->id )->array->[0], 1,
        'held for 48 hours';
    my $mail = mail_to(1);
    ok $mail, 'the offer is sent' or return;
    like $mail->{body}, qr{/tenant-signup\?place=\w+}, 'with a place link';
    like $mail->{body}, qr/48 hours|20\d\d|\d:\d\d/, 'and the deadline';
    unlike $mail->{body}, qr/child|session|payer/i, 'in signup wording';
    ($w[0]) = $mail->{body} =~ m{place=([\w-]+)};    # the token
    is $db->query( 'SELECT offer_token_hash FROM waitlist_entries WHERE id = ?', $e->id )->array->[0], sha256_hex( $w[0] ), 'only its hash is stored';
    is_deeply $WAIT->offer_signup_places( $db, $signup_id ), [], 'no place is left to offer twice';
};

subtest 'a place is read by its token while offered and unexpired' => sub {
    my $token = $w[0];
    is $WAIT->signup_place( $db, $token )->id, $w[1]->id, 'found';
    is $WAIT->signup_place( $db, 'wrong' ), undef, 'a wrong token finds nothing';
    is $WAIT->signup_place( $db, undef ), undef, 'nor no token';
    expire_offer( $w[1] );
    is $WAIT->signup_place( $db, $token ), undef, 'an expired offer is not a place';
};

subtest 'a lapsed offer passes its place to the next in line' => sub {
    is_deeply $WAIT->lapse_signup_offers( $db, $signup_id ), [ $w[1]->id ], 'the expired one lapses';
    is state_of( $w[1] ), 'lapsed', 'lapsed';
    is state_of( $w[3] ), 'offered', 'the next waiting is offered';
    is place_day_of( $w[3] ), place_day_of( $w[2] ), 'the same place';
    is $db->query( q{SELECT offer_expires_at > now() + interval '47 hours' FROM waitlist_entries WHERE id = ?}, $w[3]->id )->array->[0], 1,
        'with a fresh 48 hours';
    is remaining(), 0, 'no more taken than before';
    my @mail = drain();
    ok( ( grep { $_->{to} eq 'p1@wait.test' && $_->{subject} =~ /lapsed|gone/i } @mail ), 'the lapse is told' );
    ok( ( grep { $_->{to} eq 'p3@wait.test' && $_->{body} =~ m{place=} } @mail ), 'and the next is offered' );
    is_deeply $WAIT->lapse_signup_offers( $db, $signup_id ), [], 'nothing lapses twice';
    ok join_signup( person(1) ), 'a lapsed person may wait again';
    $w[4] = $WAIT->find( $db, { email => 'p1@wait.test', state => 'waiting' }, 'id' );
};

subtest 'a declined offer passes at once' => sub {
    my $e = $WAIT->find( $db, { id => $w[2]->id }, 'id' );
    my $next = $e->decline_signup($db);
    is state_of( $w[2] ), 'left', 'left';
    is $next->id, $w[4]->id, 'the next waiting is returned';
    is state_of( $w[4] ), 'offered', 'and offered';
    is place_day_of( $w[4] ), place_day_of( $w[2] ), 'the same place';
    throws_ok { $e->decline_signup($db) } qr/not offered|cannot become/, 'declining twice is refused';
    my $e3 = $WAIT->find( $db, { id => $w[3]->id }, 'id' );
    is $e3->decline_signup($db), undef, 'with nobody waiting the place just goes free';
    is remaining(), 1, 'one place is free';
};

subtest 'only when nobody waits does a place go to whoever arrives' => sub {
    is remaining(), 1, 'a free place';
    is_deeply $WAIT->offer_signup_places( $db, $signup_id ), [], 'nobody to offer to';
};

subtest 'accepting records the studio on the place' => sub {
    my $admin  = Test::Registry::Fixtures::create_user( $dao,
        { username => 'sw_admin', name => 'SW Admin', email => 'admin@sw.test', user_type => 'admin' } );
    my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'SW Studio', slug => 'swstudio', users => [$admin] } )->id;
    my $e = $WAIT->find( $db, { id => $w[4]->id }, 'id' );
    my $done = $e->accept_signup( $db, $tenant );
    is $done->state, 'accepted', 'accepted';
    is $done->tenant_id, $tenant, 'with the studio';
    throws_ok { $e->accept_signup( $db, $tenant ) } qr/cannot become/, 'once';
    my $late = join_signup( person(5) );
    $db->query( q{UPDATE waitlist_entries SET state = 'offered', offered_at = now(), place_day = ?, offer_expires_at = now() - interval '1 minute',
                  offer_token_hash = 'late' WHERE id = ?}, $METER->place_day( $db, 'new studio signup' ), $late->id );
    throws_ok { $late->accept_signup( $db, $tenant ) } qr/cannot become/, 'an expired offer cannot be accepted';
    $db->query( q{UPDATE waitlist_entries SET state = 'left' WHERE id = ?}, $late->id );
};

subtest 'child waitlists are untouched by the signup sweep and vice versa' => sub {
    my $payer = Test::Registry::Fixtures::create_user( $db, { username => 'sw_payer', name => 'SW Payer', email => 'sw_payer@test.local' } );
    my $kid   = Registry::DAO::FamilyMember->create( $db, { family_id => $payer->id, child_name => 'SW Kid', birth_date => '2015-01-01' } );
    my $s = scalar make_session( $db, days => [ map { days_from_now($_) } 30 .. 32 ], capacity => 1,
        waitlist => { kind => 'queue', offer_hold_hours => 48 } );
    $WAIT->join_and_tell( $db, { resource_id => $s->id, family_member_id => $kid->id, payer_user_id => $payer->id } );
    join_signup( person(6) );
    is_deeply [ $WAIT->resources_waiting($db) ], [ $s->id ], 'the child sweep sees only the session';
    is_deeply $WAIT->limited_resources_waiting($db), [$signup_id], 'the signup sweep sees only the limited resource';
    is scalar( () = $WAIT->waiting_entries( $db, $signup_id ) ), 0, 'child lines hold no signup entries';
    is $WAIT->offer_signup_places( $db, $signup_id )->@*, 1, 'the signup line offers its own';
    is state_of( $WAIT->find( $db, { family_member_id => $kid->id }, 'id' ) ), 'waiting', 'and leaves the child waiting';
};

subtest 'two offers at once for the last place offer it once' => sub {
    $db->query( q{DELETE FROM waitlist_entries WHERE resource_id = ?}, $signup_id );
    open_places(1);
    my @two = map { join_signup( person($_) ) } 11, 12;
    my $uri = $test_db->uri;
    pipe( my $child_reads, my $parent_writes ) or die "pipe: $!";
    pipe( my $parent_reads, my $child_writes ) or die "pipe: $!";
    my $pid = fork() // die "fork: $!";
    unless ($pid) {
        forget_inherited_handles();
        close $_ for $parent_writes, $parent_reads;
        readline $child_reads;
        my $bdb = Registry::DAO->new( url => $uri )->db;
        print $child_writes( eval { scalar $WAIT->offer_signup_places( $bdb, $signup_id )->@* } // "error: $@" );
        close $child_writes;
        POSIX::_exit(0);
    }
    close $_ for $child_reads, $child_writes;
    my $adb = Registry::DAO->new( url => $uri )->db;
    my $tx  = $adb->begin;
    my $got = $WAIT->offer_signup_places( $adb, $signup_id );    # holds the lock until it commits
    my $holder = $adb->query('SELECT pg_backend_pid()')->array->[0];
    print $parent_writes "go\n";
    $parent_writes->flush;
    my ( $blocked, $deadline ) = ( 0, time + 30 );
    until ( $blocked || waitpid( $pid, POSIX::WNOHANG() ) || time > $deadline ) {
        select undef, undef, undef, 0.05;
        $blocked = $db->query( 'SELECT count(*) FROM pg_stat_activity WHERE ? = ANY (pg_blocking_pids(pid))', $holder )->array->[0];
    }
    $tx->commit;
    reap($pid);
    my $other = do { local $/; readline $parent_reads } // q{};
    ok $blocked, 'the second offer waited behind the first';
    is scalar @$got, 1, 'the first offered the place';
    is $other, 0, 'the second found it taken and offered none';
    is $db->query( q{SELECT count(*) FROM waitlist_entries WHERE state = 'offered' AND resource_id = ?}, $signup_id )->array->[0], 1,
        'one place, one offer';
};

subtest 'lapsed, declined and accepted tokens find nothing' => sub {
    my $tenant = $db->query( q{SELECT id FROM registry.tenants WHERE slug = 'swstudio'} )->array;
    my $place = sub ($n) {    # a fresh offered entry, its token known
        my $e = $WAIT->join_signup( $db, person($n) );
        my $token = "token-$n";
        $db->query( q{UPDATE waitlist_entries SET state = 'offered', offered_at = now(), place_day = current_date,
                      offer_expires_at = now() + interval '48 hours', offer_token_hash = ? WHERE id = ?}, sha256_hex($token), $e->id );
        return ( $WAIT->find( $db, { id => $e->id }, 'id' ), $token );
    };
    my ( $declined, $dt ) = $place->(21);
    is $WAIT->signup_place( $db, $dt )->id, $declined->id, 'a live token finds its place';
    $declined->decline_signup($db);
    is $WAIT->signup_place( $db, $dt ), undef, 'declined: nothing';
    my ( $lapsing, $lt ) = $place->(22);
    expire_offer($lapsing);
    $WAIT->lapse_signup_offers( $db, $signup_id );
    is $WAIT->signup_place( $db, $lt ), undef, 'lapsed: nothing';
    throws_ok { $lapsing->accept_signup( $db, $tenant->[0] ) } qr/cannot become/, 'and it cannot be accepted';
    my ( $taken, $tt ) = $place->(23);
    $taken->accept_signup( $db, $tenant->[0] );
    is $WAIT->signup_place( $db, $tt ), undef, 'accepted: nothing';
    throws_ok { $taken->accept_signup( $db, $tenant->[0] ) } qr/cannot become/, 'and it cannot be accepted again';
    throws_ok { $declined->accept_signup( $db, $tenant->[0] ) } qr/cannot become/, 'a declined place cannot be accepted';
};

done_testing;
