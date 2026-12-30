#!/usr/bin/env perl
# ABOUTME: Republishing through offer-publishing loses nothing: it is refused for a version with terms that its pages do not have.
# ABOUTME: All that they have goes on into the new version, and a column that nobody thought of fails here.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;

use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows join_tenant publish_offer );
use Test::Registry::Mojo;
use Test::Registry::Offers qw( instalment_plan offer_terms published_as_migrated );
use Test::Registry::Sessions qw( make_session makeup_use );
use Registry::DAO::Offer;
use Registry::DAO::OfferVersion;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
import_all_workflows($dao);
Test::Registry::Fixtures::create_tenant( $dao, { name => 'Clay Studio', slug => 'clay_studio' } );
my $tdao = $dao->connect_schema('clay_studio');
my $tdb  = $tdao->db;
import_all_workflows($tdao);
my $admin = Test::Registry::Fixtures::create_user( $dao,
    { username => 'clay_admin', name => 'Clay Admin', email => 'admin@clay.test', user_type => 'admin' } );
join_tenant( $dao, $admin, 'admin', 'clay_studio' );

my $n = 0;
my %PRICE = ( 'offer-price' => { price_cents => 2500, currency => 'USD', units_per_acceptance => 1, per_booking_cap => 1 } );
# A published offer whose current version carries $extra: more terms than the workflow has screens for.
sub offer_with ( %extra ) {
    my $resource = Test::Registry::Fixtures::create_resource( $tdb, { name => 'Seats ' . ++$n, kind => 'finite', capacity => 10 } );
    my $v1 = publish_offer( $dao, 'clay_studio', $admin,
        { %PRICE, 'offer-basics' => { resource_id => $resource->id, offer_name => "Offer $n" } } );
    my $policies = { $v1->policies->%*, ( $extra{allowances} ? ( allowances => [ { resource => $resource->name, units => 5 } ] ) : () ) };
    my $v2 = Registry::DAO::OfferVersion->draft( $tdb, $v1->offer_id, {
        resource_id => $resource->id, policies => $policies,
        ( map { $_ => $v1->$_ } qw( price_cents currency units_per_acceptance per_booking_cap ) ),
        payment_plans => [ { id => 'one_time', kind => 'one_time' } ],
        meters        => $extra{meters} ? [ { meter_key => 'email_sends', unit_price_cents => 0 } ] : [],
    } )->publish($tdb);
    return ( $resource, $v2 );
}

for my $case ( [ allowances => 'an allowance' ], [ meters => 'a meter' ] ) {
    my ( $kind, $what ) = @$case;
    subtest "an offer with $what is not republished" => sub {
        my ( $resource, $v2 ) = offer_with( $kind => 1 );
        my $version = sub { Registry::DAO::Offer->find( $tdb, { id => $v2->offer_id } )->current_version($tdb)->id };
        my $count   = sub { $tdb->query( 'SELECT count(*) FROM offer_versions WHERE offer_id = ?', $v2->offer_id )->array->[0] };
        my $before  = $count->();
        eval { publish_offer( $dao, 'clay_studio', $admin,
            { %PRICE, 'offer-basics' => { resource_id => $resource->id, offer_id => $v2->offer_id } } ) };
        like $@, qr/has terms that these pages do not have/, 'it is refused, saying why';
        is $version->(), $v2->id, 'its published version is unchanged';
        is $count->(), $before, 'and no version was drafted';
    };
}

subtest 'an offer with neither is republished as before' => sub {
    my $resource = Test::Registry::Fixtures::create_resource( $tdb, { name => 'Plain seats', kind => 'finite', capacity => 10 } );
    my $v1 = publish_offer( $dao, 'clay_studio', $admin,
        { %PRICE, 'offer-basics' => { resource_id => $resource->id, offer_name => 'Plain' } } );
    my $v2 = publish_offer( $dao, 'clay_studio', $admin,
        { %PRICE, 'offer-basics' => { resource_id => $resource->id, offer_id => $v1->offer_id } } );
    is $v2->version, $v1->version + 1, 'a new version is published';
};

# A version as it may stand in the table, whoever wrote it. Each case has one thing that the pages would lose.
sub stored ( $policies, @plans ) {
    my $resource = Test::Registry::Fixtures::create_resource( $tdb, { name => 'Stored ' . ++$n, kind => 'finite', capacity => 10 } );
    my $id = published_as_migrated( $tdb, "Stored $n", resource_id => $resource->id, policies => { refund => { kind => 'none' }, %$policies }, @plans ? ( payment_plans => \@plans ) : () );
    my $offer = Registry::DAO::Offer->find( $tdb, { id => Registry::DAO::OfferVersion->find( $tdb, { id => $id } )->offer_id } );
    return ( $resource, $offer );
}

subtest 'nothing that the pages do not have is lost' => sub {
    my %loses = (
        'who may run it'        => [ { run_audience => ['staff'] } ],
        'an allowance'          => [ { allowances => [ { resource => 'x', units => 5 } ] } ],
        'a refund until a date' => [ { refund => { kind => 'full_until_cutoff', cutoff_at => '2031-01-01T00:00:00Z' } } ],
        'a second plan of a kind' => [ { missed_payment => { kind => 'end' } }, map { { id => $_, kind => 'instalments', count => $_, cadence => 'monthly' } } 3, 6 ],
        'a policy that nobody thought of' => [ { refund => { kind => 'none' }, transport => { kind => 'bus' } } ],
        'a part of one that nobody thought of' => [ { change => { kind => 'none', colour => 'red' } } ],
    );
    for my $what ( sort keys %loses ) {
        my ( $resource, $offer ) = stored( $loses{$what}->@* );
        is $offer->can_have_new_version($tdb), 0, "$what: there is no button";
        ok !eval { publish_offer( $dao, 'clay_studio', $admin, { %PRICE, 'offer-basics' => { resource_id => $resource->id, offer_id => $offer->id } } ); 1 }, '... and the pages';
        like $@, qr/terms that these pages do not have/, '... refuse, and say why';
        is scalar $offer->versions($tdb)->@*, 1, '... so nothing was published';
    }
    my ( undef, $plain ) = stored( {} );
    is $plain->can_have_new_version($tdb), 1, 'without any of these there is';
};

subtest 'all that the pages have goes on, when each is sent as it was shown' => sub {
    my $session = make_session( $tdb, days => ['2031-03-02'], time_zone => 'America/New_York' );
    my $use     = makeup_use( $tdb, max_per_term => 2, on_refund => 'keep' );
    my %terms   = ( price_cents => 30050, currency => 'cad', units_per_acceptance => 2, per_booking_cap => 3 );
    my $offer   = Registry::DAO::Offer->create( $tdb, { name => 'All of it' } );
    my $v1      = $offer->draft( $tdb, offer_terms( $session->id, %terms,
        conditions    => [ { kind => 'before', at => '2020-03-01T22:30:00Z' }, { kind => 'family_holds_entitlement' } ],
        payment_plans => [ { id => 'one_time', kind => 'one_time' }, { id => 'percentage_of_sales', kind => 'percentage_of_sales', fraction => '0.0250' }, instalment_plan( surcharge_pct => 5 ) ],
        policies      => { refund => { kind => 'full_until_cutoff', cutoff_hours => 24, approval => 'required' }, use => $use, expiry => { kind => 'end_of_occurrence' }, missed_payment => { kind => 'grace', days => 4 },
            change => { kind => 'window', window_hours => 48, fee_cents => 500, targets => { offer_ids => [ $use->{offer_id} ] }, price_difference => 'charge_and_refund', approval => 'required' } } ) )->publish($tdb);
    is $offer->can_have_new_version($tdb), 1, 'it can be made again';

    # A browser with the pages themselves, each sent as it is.
    $ENV{DB_URL} = $test_db->uri;
    my $t = Test::Registry::Mojo->new('Registry');
    authenticate_as( $t, $admin );
    my %host = ( Host => 'clay_studio.localhost' );
    $t->ua->max_redirects(0);
    # Sends what is given, and follows the redirect with the same host.
    my $send = sub ( $to, $sent ) {
        $t->post_ok( $to => \%host => form => $sent )->status_is(302);
        $t->get_ok( $t->tx->res->headers->location => \%host )->status_is(200);
    };
    $t->get_ok( '/offer-publishing' => \%host )->status_is(200);
    $send->( '/offer-publishing', { offer_id => $offer->id } );
    my $form = sub { $t->tx->res->dom->at('#workflow-content form') };
    while ( $t->tx->req->url->path !~ m{/publish\z} ) {
        my %sent;
        push $sent{ $_->{name} }->@*, $_->val for grep { $_->{name} && ( ( $_->{type} // '' ) !~ /\A(?:radio|checkbox)\z/ || exists $_->{checked} ) } $form->()->find('input, select')->each;
        my $at = $t->tx->req->url->path->to_string;
        $send->( $form->()->{action}, \%sent );
        last if $t->tx->req->url->path->to_string eq $at;
    }
    like $t->tx->req->url->path, qr{/publish\z}, 'the pages are sent as they are' or return;

    my $text = $t->tx->res->dom->at('#workflow-content')->all_text =~ s/\s+/ /gr;
    like $text, qr/Instalments 3 monthly payments, with a 5(?:\.00)?% surcharge Missed payment A grace period of 4 days/, 'the last page has the instalments';
    like $text, qr/Who may choose it Only until Sunday, March 1, 2020 at 5:30 PM\. That is over, so nobody can choose it now\. Only for a child whose brother or sister already has a place here/, '... and who may choose it, with an early price that is over';
    $send->( $form->()->{action}, { action => 'publish' } );

    my $v2 = $offer->current_version($tdb);
    is $v2->version, 2, 'a new version is published';
    is_deeply { map { $_ => $v2->$_ } qw( resource_id class_project_id price_cents currency units_per_acceptance per_booking_cap conditions policies ) },
        { map { $_ => $v1->$_ } qw( resource_id class_project_id price_cents currency units_per_acceptance per_booking_cap conditions policies ) }, '... with the terms of the one before';
    is_deeply $v2->payment_plans($tdb), $v1->payment_plans($tdb), '... and its payment plans';
};

# When this fails, a version has got something new. Say in OfferVersion->has_more_than_screens that the pages do not have
# it, or give it a page and look for it in the test above. Then add it here.
subtest 'a version has no column that nobody thought of' => sub {
    my %known = (
        offer_versions              => [qw( class_project_id conditions created_at currency id offer_id per_booking_cap policies price_cents published_at resource_id superseded_at units_per_acceptance version )],
        offer_version_payment_plans => [qw( cadence count fraction id kind offer_version_id surcharge_pct )],
        offer_version_resources     => [qw( offer_version_id resource_id )],
        offer_version_meters        => [qw( currency labels meter_key offer_version_id stripe_meter_id stripe_price_id unit_price_cents )],
    );
    my %has;
    push $has{ $_->[0] }->@*, $_->[1] for $tdb->query( q{SELECT table_name, column_name FROM information_schema.columns WHERE table_schema = 'registry' AND table_name LIKE 'offer\_version%' ORDER BY 1, column_name COLLATE "C"} )->arrays->each;
    is_deeply \%has, \%known, 'the tables of a version and their columns';
};

done_testing;
