#!/usr/bin/env perl
# ABOUTME: Tests MeteringEvent allowance and remaining: read live from the holder's version, counted per holder across versions.
# ABOUTME: Pins queued and scheduled mail holding allowance, a verified domain lifting it, and counts_toward_allowance fixed at record time.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Exception;
use Mojo::JSON qw( true );

use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( import_all_workflows );
use Test::Registry::Metering qw( events_for );
use Registry::DAO;
use Registry::DAO::Entitlement;
use Registry::DAO::MeteringEvent;
use Registry::DAO::Notification;
use Registry::DAO::Offer;
use Registry::DAO::OfferVersion;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::PriceOps::PlatformTerms ();

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
import_all_workflows($dao);
my $db = $dao->db;

my $EMAIL = '00000000-0000-0000-0001-000000000002';    # the seeded `email sending` resource
my $SOLO  = $Registry::PriceOps::PlatformTerms::SOLO_OFFER_ID;

# Solo's current terms plus email sending and a 200 bulk allowance, published as the next Solo version.
sub publish_metered_solo () {
    my $current = Registry::DAO::Offer->find( $db, { id => $SOLO } )->current_version($db);
    my $set     = $db->query( 'SELECT array_agg(resource_id) FROM registry.offer_version_resources
                                WHERE offer_version_id = ?', $current->id )->array->[0];
    return Registry::DAO::OfferVersion->draft( $db, $SOLO, {
        resource_ids => [ ( grep { $_ ne $EMAIL } @$set ), $EMAIL ],
        ( map { $_ => $current->$_ } qw( price_cents currency units_per_acceptance per_booking_cap ) ),
        policies => { %{ $current->policies }, allowances => [ {
            resource => 'email sending', labels => { bulk => true }, units => 200,
            lifted_by => [ { kind => 'holder_has_verified_domain' } ] } ] },
        meters        => [ { meter_key => 'email_sends', unit_price_cents => 0 } ],
        payment_plans => [ { id => 'revenue_share', kind => 'percentage_of_sales', fraction => 0.05 } ],
    } )->publish($db);
}

my $admin = Test::Registry::Fixtures::create_user( $dao,
    { username => 'rem_admin', name => 'Rem Admin', email => 'admin@rem.test', user_type => 'admin' } );
my $made = 0;
sub new_studio ( $slug, %o ) {
    my $tenant = Registry::DAO::Tenant->provision( $db, { name => "Studio $slug", slug => $slug, users => [$admin] } );
    accept_current($tenant) unless $o{bare};
    return { tenant => $tenant, db => $dao->connect_schema($slug)->db };
}
sub accept_current ($tenant) {
    my $v = Registry::DAO::Offer->find( $db, { id => $SOLO } )->current_version($db);
    return Registry::DAO::Tenant->accept_platform_offer( $db, $tenant,
        { offer_version_id => $v->id, payment_plan_id => 'revenue_share' } )->{entitlement};
}
sub ent_of ($tenant) {
    my $row = $db->query( q{SELECT * FROM registry.entitlements WHERE holder_tenant_id = ? AND state = 'active'
                             ORDER BY created_at DESC, id LIMIT 1}, $tenant->id )->expand->hash;
    return Registry::DAO::Entitlement->new( $row->%* );
}
sub uuid () { $db->query('SELECT gen_random_uuid()')->array->[0] }

sub record_bulk ( $s, $n, %labels ) {
    Registry::DAO::MeteringEvent->record( $s->{db}, {
        meter_key => 'email_sends', resource => 'email sending', source_kind => 'notification', source_id => uuid(),
        labels => { type => 'message_announcement', bulk => true, %labels } } ) for 1 .. $n;
}
sub record_one_bulk ($s) { record_bulk( $s, 1 ); events_for( $db, holder_tenant_id => $s->{tenant}->id )->[-1] }

my $users = 0;
sub queue_bulk ( $s, $n, %o ) {
    for ( 1 .. $n ) {
        my $user = Registry::DAO::User->create( $s->{db}, { username => 'rem_u' . ++$users, name => 'U', email => "u$users\@rem.test", user_type => 'parent' } );
        my $note = Registry::DAO::Notification->create( $s->{db}, {
            user_id => $user->id, type => $o{type} // 'message_announcement', channel => 'email', subject => 's', message => 'm' } );
        $s->{db}->update( 'notifications', { created_at => \"now() - interval '$o{created}'" }, { id => $note->id } ) if $o{created};
    }
}
sub schedule_message ( $s, %o ) {
    my $msg = $s->{db}->insert( 'messages', { sender_id => $admin->id, subject => 's', body => 'b', message_type => 'announcement',
        scope => 'tenant-wide', scheduled_for => \"now() + interval '1 day'" }, { returning => '*' } )->hash;
    $s->{db}->insert( 'message_recipients', { message_id => $msg->{id}, recipient_id => uuid() } ) for 1 .. $o{recipients};
}

sub remaining ( $ent, $resource, $labels, %opt ) { Registry::DAO::MeteringEvent->remaining( $db, $ent, $resource, $labels, %opt ) }

my $studio = new_studio('allowstudio');    # on a Solo version that carries no allowance yet
my $v_a = publish_metered_solo();
ent_of( $studio->{tenant} )->end( $db, 'expired', 'superseded' );
my $solo = accept_current( $studio->{tenant} );
is $solo->offer_version_id, $v_a->id, 'the studio holds the metered Solo version';

subtest 'no allowance on the version: no limit' => sub {
    my $platform = Registry::DAO::Entitlement->find( $db, { id => '00000000-0000-0000-0004-000000000003' } );
    is remaining( $platform, 'email sending', { bulk => true } ), undef, 'Platform email sending is unlimited';
    is Registry::DAO::MeteringEvent->allowance( $db, $platform, 'email sending', { bulk => true } ), undef, 'and has no allowance';
};

subtest '200 bulk emails per holder, whatever version they were sent under' => sub {
    record_bulk( $studio, 150 );
    is remaining( $solo, 'email sending', { bulk => true } ), 50, '150 used';
    publish_metered_solo();
    $solo->end( $db, 'expired', 'superseded' );
    my $next = accept_current( $studio->{tenant} );
    isnt $next->offer_version_id, $solo->offer_version_id, 'a new version';
    $solo = $next;
    is remaining( $solo, 'email sending', { bulk => true } ), 50, 'a new version does not reset it';
    is remaining( $solo, 'email sending', { bulk => false } ), undef, 'non-bulk mail is not limited';
    is_deeply Registry::DAO::MeteringEvent->allowance( $db, $solo, 'email sending', { bulk => true } ), { units => 200, used => 150 }, 'units and used';
};

subtest 'queued and scheduled bulk mail holds allowance; abandoned mail does not' => sub {
    queue_bulk( $studio, 5 );
    queue_bulk( $studio, 3, created => '4 days' );
    queue_bulk( $studio, 2, type => 'general' );
    schedule_message( $studio, recipients => 7 );
    $studio->{db}->insert( 'messages', { sender_id => $admin->id, subject => 's', body => 'b', message_type => 'emergency',
        scope => 'tenant-wide', scheduled_for => \"now() + interval '1 day'" } );
    is remaining( $solo, 'email sending', { bulk => true } ), 38, '5 queued and 7 scheduled hold allowance';
    is remaining( $solo, 'email sending', { bulk => true }, pending => 0 ), 50, 'pending => 0 reads the ledger alone';
};

subtest 'a verified domain lifts it, and mail sent then never counts' => sub {
    my $lapse = new_studio('lapsestudio');
    my $ent   = ent_of( $lapse->{tenant} );
    $ent->end( $db, 'expired', 'superseded' );
    publish_metered_solo();
    $ent = accept_current( $lapse->{tenant} );
    record_bulk( $lapse, 150 );
    queue_bulk( $lapse, 5 );
    is remaining( $ent, 'email sending', { bulk => true } ), 45, 'before: 45';
    my $domain = $db->insert( 'tenant_domains', { tenant_id => $lapse->{tenant}->id, domain => 'lapse.example.com', status => 'verified', verified_at => \'now()' }, { returning => '*' } )->hash;
    is remaining( $ent, 'email sending', { bulk => true } ), undef, 'verified: no limit';
    is_deeply Registry::DAO::MeteringEvent->allowance( $db, $ent, 'email sending', { bulk => true }, at => '2000-01-01T00:00:00Z' ),
        { units => 200, used => 150 + 5 }, 'judged at a time before it was verified, it is not lifted';
    my $e = record_one_bulk($lapse);
    ok !$e->{labels}{counts_toward_allowance}, 'mail sent then does not count';
    $db->update( 'tenant_domains', { status => 'pending' }, { id => $domain->{id} } );
    is remaining( $ent, 'email sending', { bulk => true } ), 45, 'a lapsed domain does not respend';
    ok( ( record_one_bulk($lapse) )->{labels}{counts_toward_allowance}, 'mail sent after the lapse counts' );
    is remaining( $ent, 'email sending', { bulk => true } ), 44, 'and spends';
};

subtest 'an event with no entitlement that carries the label counts in used' => sub {
    my $solo_used = Registry::DAO::MeteringEvent->allowance( $db, $solo, 'email sending', { bulk => true }, pending => 0 )->{used};
    # the backfill's shape: no entitlement, the label already fixed
    $db->insert( 'registry.metering_events', { holder_tenant_id => $studio->{tenant}->id, meter_key => 'email_sends',
        resource_id => $db->query( q{SELECT id FROM registry.resources WHERE name = 'email sending'} )->array->[0],
        reason => 'no_entitlement', quantity => 1, source_kind => 'notification', source_id => uuid(),
        labels => { -json => { bulk => true, counts_toward_allowance => true } } } );
    is Registry::DAO::MeteringEvent->allowance( $db, $solo, 'email sending', { bulk => true }, pending => 0 )->{used}, $solo_used + 1,
        'it counts toward the holder\'s allowance';
};

subtest 'a bulk email from a studio with a verified domain is recorded not counting' => sub {
    my $v = new_studio('verifiedstudio');
    $db->insert( 'tenant_domains', { tenant_id => $v->{tenant}->id, domain => 'verified.example.com', status => 'verified', verified_at => \'now()' } );
    ok !( record_one_bulk($v) )->{labels}{counts_toward_allowance}, 'false';
};

subtest 'no limit period yet' => sub {
    $db->query( q{UPDATE registry.resources SET limits = ?::jsonb WHERE name = 'new studio signup'},
        '[{"meter":"tenant_signups","counts":"everyone","units":10,"when_full":"refuse","period":{"kind":"day","zone":"UTC"}}]' );
    throws_ok { remaining( undef, 'new studio signup', {} ) } qr/no limit period/, 'croaks until the day period is built';
    $db->query( q{UPDATE registry.resources SET limits = '[]' WHERE name = 'new studio signup'} );
    is remaining( undef, 'new studio signup', {} ), undef, 'a resource with no limit has none';
};

subtest 'remaining never goes below zero' => sub {
    record_bulk( $studio, 80 );
    is remaining( $solo, 'email sending', { bulk => true } ), 0, 'past the allowance leaves 0';
};

subtest 'a use with no entitlement never counts toward an allowance' => sub {
    my $bare = new_studio( 'barestudio', bare => 1 );
    my $e = record_one_bulk($bare);
    ok $e->{reason}, 'recorded with a reason';
    is $e->{labels}{counts_toward_allowance}, JSON::PP::false, 'counts_toward_allowance is false';
};

subtest 'lock_for takes a transaction lock' => sub {
    my $tx = $db->begin;
    lives_ok { Registry::DAO::MeteringEvent->lock_for( $db, 'x' ) } 'taken';
    my $n = $db->query( q{SELECT count(*) FROM pg_locks WHERE locktype = 'advisory' AND pid = pg_backend_pid()} )->array->[0];
    is $n, 1, 'held';
    $tx->commit;
};

subtest 'a decoded JSON true that is not a JSON::PP::Boolean still matches' => sub {
    note "JSON::PP $JSON::PP::VERSION; JSON::PP::true is ", ref(JSON::PP::true) || 'a plain scalar',
        '; Mojo::JSON from_json true is ', ref( Mojo::JSON::from_json('[true]')->[0] ) || 'a plain scalar';
    # Simulates a Perl whose JSON decoder hands back a plain 1 for true, as CI's does.
    my $plain; $plain = sub ($v) {
        ref $v eq 'HASH' ? { map { $_ => $plain->( $v->{$_} ) } keys %$v }
      : ref $v eq 'ARRAY' ? [ map { $plain->($_) } @$v ]
      : ref $v eq 'JSON::PP::Boolean' ? ( $v ? 1 : 0 ) : $v };
    my $want = Registry::DAO::MeteringEvent->allowance( $db, $solo, 'email sending', { bulk => true } );
    my $real = \&Mojo::JSON::from_json;
    no warnings 'redefine';
    local *Mojo::Pg::Results::from_json = sub { $plain->( $real->(@_) ) };
    my $a = Registry::DAO::MeteringEvent->allowance( $db, $solo, 'email sending', { bulk => true } );
    ok $want->{used} > 0, 'something is spent and queued';
    is_deeply $a, $want, 'the same allowance, spent and queued';
};

done_testing;
