# ABOUTME: Bulk mail is held at send only past the version's allowance, as a backstop for what compose let through.
# ABOUTME: Held mail stays queued and is logged at warn; sign-in links are never held; no grant of email sending holds all bulk mail.
#
# #21, unit D. #438 established that signup is scriptable -- a session cookie, a
# CSRF token, a checked box and four fields -- so without a cap a minted tenant
# could spend the platform's sending reputation on day one. #438 closed with a
# per-IP PROVISIONING limit, which throttles how fast tenants are created and
# says nothing about what one sends once it exists.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use experimental 'signatures';

use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::SoloVersion qw( accept_solo );
use Test::Registry::Helpers qw( import_all_workflows );
use Mojo::JSON qw( true );
use Registry::DAO::MeteringEvent;
use Registry::DAO::Tenant;
use Registry::DAO;
use Registry::DAO::User;
use Registry::DAO::Notification;
use Registry::Job::SendNotifications;
use Registry::DAO::Entitlement;
use Registry::DAO::Offer;
use Test::Registry::Offers qw( offer_terms );

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
import_all_workflows($dao);
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;

{
    package QuietLog;
    sub new { bless { warn => [] }, shift }
    sub warn { push @{ $_[0]{warn} }, $_[1] }
    sub info {} sub debug {} sub error {}
    sub warns { @{ $_[0]{warn} } }
}


my $n = 0;
# A studio on Solo's current version (200 bulk emails until a domain is verified),
# or with no plan at all when $bare.
sub studio ( $slug, %o ) {
    my $tenant = Test::Registry::Fixtures::create_tenant( $db, { name => "Studio $slug", slug => $slug } );
    accept_solo( $db, $tenant ) unless $o{bare};
    return { slug => $slug, tenant => $tenant, db => $dao->connect_schema($slug)->db };
}

sub record_bulk ( $s, $count ) {
    Registry::DAO::MeteringEvent->record( $s->{db}, {
        meter_key => 'email_sends', resource => 'email sending', source_kind => 'notification',
        source_id => $db->query('SELECT gen_random_uuid()')->array->[0],
        labels    => { type => 'message_announcement', bulk => true } } ) for 1 .. $count;
}

# Queued directly, as a race past compose would leave them.
sub queue ( $s, $type, $count ) {
    my @ids;
    for ( 1 .. $count ) {
        $n++;
        my $u = Registry::DAO::User->create( $db, {
            username => "cap_p_$n", name => "Cap Parent $n", user_type => 'parent', email => "cap_p_$n\@test.local" } );
        $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $s->{slug}, $u->id );
        push @ids, Registry::DAO::Notification->create( $s->{db}, {
            user_id => $u->id, type => $type, channel => 'email', subject => 's', message => 'm', metadata => {} } )->id;
    }
    return \@ids;
}

sub drain ($s) {
    my $log = QuietLog->new;
    return ( Registry::Job::SendNotifications->send_for_tenant( $dao, $s->{slug}, $log ), $log );
}

sub verify_domain ($s) {
    $db->insert( 'tenant_domains', { tenant_id => $s->{tenant}->id, domain => "$s->{slug}.example.com",
        status => 'verified', verified_at => \'now()', render_domain_id => "rdm_$s->{slug}" } );
}

subtest 'a studio over its allowance at send is held, with a warning' => sub {
    my $s = studio('cap_over');
    record_bulk( $s, 199 );
    is Registry::Job::SendNotifications->send_allowance( $s->{db}, $s->{slug} ), 1, 'one left of 200';

    my $queued = queue( $s, 'message_announcement', 2 );
    my ( $r, $log ) = drain($s);
    is_deeply [ @$r{qw( sent held )} ], [ 1, 1 ], 'one sent, one held';
    like join( '', $log->warns ), qr/tenant cap_over reached its bulk allowance at send; 1 held \(compose should have refused\)/,
        'and the log says so at warn';

    my @unsent = grep { !$_->{sent_at} } map { $db->query( "SELECT sent_at, failed_at FROM cap_over.notifications WHERE id = ?", $_ )->hash } @$queued;
    is scalar @unsent, 1, 'the held row is still queued';
    ok !defined $unsent[0]{failed_at}, 'and not marked failed: held, not broken';
};

subtest 'sign-in links are never held' => sub {
    my $s = studio('cap_signin');
    record_bulk( $s, 200 );
    is Registry::Job::SendNotifications->send_allowance( $s->{db}, $s->{slug} ), 0, 'the allowance is spent';

    queue( $s, 'magic_link_login', 1 );
    queue( $s, 'enrollment_confirmation', 1 );
    queue( $s, 'message_emergency', 1 );
    queue( $s, 'message_announcement', 1 );
    my ( $r, $log ) = drain($s);
    is_deeply [ @$r{qw( sent held )} ], [ 3, 1 ], 'a link, a confirmation and an emergency went; the announcement was held';
};

subtest 'a verified domain sends everything' => sub {
    my $s = studio('cap_verified');
    record_bulk( $s, 200 );
    verify_domain($s);
    is Registry::Job::SendNotifications->send_allowance( $s->{db}, $s->{slug} ), undef, 'no limit once verified';

    queue( $s, 'message_announcement', 2 );
    my ( $r, $log ) = drain($s);
    is_deeply [ @$r{qw( sent held )} ], [ 2, 0 ], 'nothing held';
    is scalar( () = $log->warns ), 0, 'and nothing warned';
};

subtest 'no grant of email sending: bulk mail is held' => sub {
    my $s = studio( 'cap_nogrant', bare => 1 );
    is Registry::Job::SendNotifications->send_allowance( $s->{db}, $s->{slug} ), 0, 'absence is not zero, but nothing may go';

    queue( $s, 'message_announcement', 2 );
    queue( $s, 'magic_link_login', 1 );
    my ( $r, undef ) = drain($s);
    is_deeply [ @$r{qw( sent held )} ], [ 1, 2 ], 'the sign-in link went; the bulk mail is held';
};

subtest 'an entitlement the tenant wrote in its own schema grants nothing' => sub {
    my $s = studio( 'cap_clone', bare => 1 );
    my $h = $s->{db};
    # The same grant, written in the tenant's own schema, with no allowance: its
    # cloned tables are the tenant's to write, so they cannot speak for the platform.
    my $resource = $h->insert( 'resources', { name => 'email sending', kind => 'unbounded' },
        { returning => 'id' } )->hash->{id};
    my $version = Registry::DAO::Offer->create( $h, { name => 'Our own email' } )
        ->draft( $h, offer_terms($resource) )->publish($h);
    $h->insert( 'tenants', { id => $s->{tenant}->id, name => 'Studio cap_clone', slug => 'cap_clone' },
        { on_conflict => undef } );
    Registry::DAO::Entitlement->create( $h, {
        holder_tenant_id => $s->{tenant}->id, offer_version_id => $version->id,
        payment_plan_id  => 'pay', starts_at => '2020-01-01T00:00:00Z' } );
    is Registry::Job::SendNotifications->send_allowance( $h, $s->{slug} ), 0, 'still no grant';
};

subtest 'an entitlement starting tomorrow grants nothing today' => sub {
    my $s = studio( 'cap_later', bare => 1 );
    my ($resource) = $db->select( 'registry.resources', 'id', { name => 'email sending' } )->arrays->flatten->each;
    my $version = Registry::DAO::Offer->create( $db, { name => 'Email from tomorrow' } )
        ->draft( $db, offer_terms($resource) )->publish($db);
    Registry::DAO::Entitlement->create( $db, {
        holder_tenant_id => $s->{tenant}->id, offer_version_id => $version->id,
        payment_plan_id  => 'pay', starts_at => $db->query(q{SELECT now() + interval '1 day'})->array->[0] } );
    is Registry::Job::SendNotifications->send_allowance( $s->{db}, $s->{slug} ), 0, 'no grant until it starts';
};

subtest 'the platform tenant: its own entitlement has no allowance, and ending it holds bulk mail' => sub {
    is Registry::Job::SendNotifications->send_allowance( $db, 'registry' ), undef, 'no limit while it holds email sending';
    Registry::DAO::Entitlement->find( $db, { id => '00000000-0000-0000-0004-000000000003' } )
        ->end( $db, 'expired', 'ended by the send test' );
    is Registry::Job::SendNotifications->send_allowance( $db, 'registry' ), 0, 'held once the entitlement has ended';
};

subtest 'the daily cap is gone' => sub {
    ok !Registry::Job::SendNotifications->can('unverified_daily_cap'), 'no unverified_daily_cap';
    ok !$db->query(q{SELECT 1 FROM registry.platform_settings WHERE key = 'unverified_tenant_daily_mail_cap'})->rows,
        'and no setting for it';
};

done_testing;
