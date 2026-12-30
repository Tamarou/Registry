#!/usr/bin/env perl
# ABOUTME: Taking back an offer on the screens: from the button on Payments to the last page, for a tenant's admin and the platform's.
# ABOUTME: The page says what it means before the button, nobody else gets in, and the publishing pages say that an offer is off sale.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use utf8;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Audiences;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows publish_offer );
use Test::Registry::Mojo;
use Test::Registry::Offers qw( instalment_plan offer_terms );
use Test::Registry::Sessions qw( make_session makeup_use session_offer );
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO::Entitlement;
use Registry::DAO::Offer;
use Registry::DAO::OfferVersion;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRun;
use Registry::PriceOps::PlatformTerms qw( $SOLO_OFFER_ID );

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $rdb     = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $audiences = Test::Registry::Audiences->new( db => $rdb, slug => 'clayhouse' );
my %user      = map { $_->[0] => $_->[1] } $audiences->audiences;

# Another tenant, with an admin of its own.
my sub another_tenant ( $slug, $is_on_solo = 1 ) {
    my $tenant = Registry::DAO::Tenant->provision( $rdb, { name => ucfirst $slug, slug => $slug, users => [] } );
    my $admin  = Registry::DAO::User->create( $rdb, { username => "${slug}_admin", name => 'Another Admin', user_type => 'admin', email => "admin\@$slug.test" } );
    accept_solo( $rdb, $tenant ) if $is_on_solo;
    $tenant->add_user( $rdb, $admin, 0, 'admin' );
    $rdb->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $slug, $admin->id );
    return ( $tenant, $admin );
}
my ( undef, $kiln_admin ) = another_tenant('kilnyard');
my %in = ( registry => $rdb, map { $_ => $dao->connect_schema($_)->db } qw( clayhouse kilnyard ) );

# A client for $user, or a visitor's, which follows no redirect. Each has a session of its own.
my sub client ( $user = undef ) {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    authenticate_as( $t, $user ) if $user;
    return $t;
}
my %host  = ( registry => $audiences->platform_host, clayhouse => $audiences->tenant_host, kilnyard => 'kilnyard.localhost' );
my %admin = ( registry => $user{'platform admin'}, clayhouse => $user{'tenant admin'}, kilnyard => $kiln_admin );

my sub words_of ($node) { return $node ? $node->all_text =~ s/\s+/ /gr =~ s/\A | \z//gr : undef }
my sub main_of  ($t)    { return $t->tx->res->dom->at('#workflow-content') // $t->tx->res->dom->at('main') }
my sub said     ($t)    { return words_of( main_of($t) ) }
my sub button_of ($t)   { return main_of($t)->find('form button')->map( sub { words_of($_) } )->to_array }

# Follows the redirect of the last answer.
my sub follow ( $t, $host, $what ) {
    $t->status_is( 302, $what );
    return $t->get_ok( $t->tx->res->headers->location => { Host => $host } )->status_is(200);
}

# Sends the page's form with its own hidden fields and %more. The answer may be a page or a redirect.
my sub press ( $t, $host, %more ) {
    my $form = main_of($t)->at('form');
    my %sent = map { $_->{name} => $_->{value} } $form->find('input[type=hidden]')->each;
    return $t->post_ok( $form->{action} => { Host => $host } => form => { %sent, %more } );
}

# From Payments to the list of offers, by the button there.
my sub to_list ( $t, $host ) {
    $t->get_ok( '/offer-publishing' => { Host => $host } )->status_is( 200, 'Payments' );
    my $form = main_of($t)->find('form')->first( sub { ( words_of( $_->at('button') ) // '' ) eq 'Take back an offer' } );
    ok $form, 'has the button' or return $t;
    is $form->{method}, 'post', '... which begins a run';
    $t->post_ok( $form->{action} => { Host => $host } => form => {} );
    return follow( $t, $host, '... and leads on' );
}
my sub to_confirm ( $t, $host, $offer ) {
    to_list( $t, $host );
    press( $t, $host, offer => $offer->id );
    return follow( $t, $host, 'an offer is chosen' );
}

my $made = 0;
my sub resource ($db)  { return Test::Registry::Fixtures::create_resource( $db, { name => 'Room ' . ++$made, kind => 'finite', capacity => 10 } ) }
my sub offer_for ( $db, $name, $resource_id, %terms ) {
    my $offer = Registry::DAO::Offer->create( $db, { name => $name } );
    $offer->draft( $db, offer_terms( $resource_id, %terms ) )->publish($db);
    return $offer;
}
my sub offer ( $db, $name, %terms ) { return offer_for( $db, $name, resource($db)->id, %terms ) }
my sub held_by ( $db, $offer, $count ) {
    for ( 1 .. $count ) {
        my $person = Registry::DAO::User->create( $db, { username => 'holder_' . ++$made, name => 'Holder', email => "holder$made\@holders.test", user_type => 'parent' } );
        Registry::DAO::Entitlement->create( $db, { holder_user_id => $person->id, offer_version_id => $offer->newest_published($db)->id,
            payment_plan_id => 'pay', starts_at => '2020-01-01T00:00:00Z' } );
    }
    return;
}
my sub is_removed ( $db, $offer ) { return defined Registry::DAO::Offer->find( $db, { id => $offer->id } )->removed_at }

# What the list says beside each radio button.
my sub labels ($t) { return main_of($t)->find('input[type=radio] + label')->map( sub { words_of($_) } )->to_array }

subtest 'an admin takes an offer off sale and then removes it' => sub {
    for my $slug (qw( clayhouse registry )) {
        my ( $t, $host, $db ) = ( client( $admin{$slug} ), $host{$slug}, $in{$slug} );
        my $offer = offer( $db, 'Wheel nights' );

        to_list( $t, $host );
        is words_of( $t->tx->res->dom->at('h1') ), 'Take back an offer', "$slug: the list";
        ok +( grep { $_ eq 'Wheel nights, $20, on sale' } labels($t)->@* ), '... with the offer, its price and its state' or diag explain labels($t);
        press( $t, $host, offer => $offer->id );
        follow( $t, $host, 'it is chosen' );
        is_deeply button_of($t), ['Take it off sale'], 'one button';
        press( $t, $host );
        follow( $t, $host, 'it is pressed' );
        is words_of( $t->tx->res->dom->at('h1') ), 'Done', 'the last page';
        like said($t), qr/"Wheel nights" is off sale\. Nobody new can accept it, and whoever holds it keeps what they have\./, '... says what was done';
        is main_of($t)->at('a[href="/offer-publishing"]')->text, 'Go to Payments', '... and leads back';
        is $offer->state($db), 'off_sale', '... and it is so';

        to_list( $t, $host );
        ok +( grep { $_ eq 'Wheel nights, $20, off sale' } labels($t)->@* ), 'the second time begins at the list, which says so';
        press( $t, $host, offer => $offer->id );
        follow( $t, $host, 'it is chosen again' );
        is_deeply button_of($t), ['Remove this offer'], 'the other button';
        press( $t, $host );
        follow( $t, $host, 'it is pressed' );
        like said($t), qr/"Wheel nights" was removed\./, 'the last page says so';
        ok is_removed( $db, $offer ), '... and it is so';
        to_list( $t, $host );
        ok !( grep {/Wheel nights/} labels($t)->@* ), '... and the list has it no more';

        # A link to the workflow begins at the list too.
        $t->get_ok( '/offer-withdrawal' => { Host => $host } );
        $t->get_ok( $t->tx->res->headers->location => { Host => $host } ) if $t->tx->res->is_redirect;
        $t->status_is(200)->element_exists( '#workflow-content offer-choice', 'as a link to it does' );
    }
};

subtest 'the page says what it means before the button' => sub {
    my ( $slug, $db ) = ( 'kilnyard', $in{kilnyard} );
    my ( $t, $host ) = ( client( $admin{$slug} ), $host{$slug} );
    to_list( $t, $host );
    like said($t), qr/You have no offers yet\. Publish one from Payments\./, 'without an offer the list says so';
    is_deeply button_of($t), [], '... and has no button';
    like said($t), qr/You see what it means before anything changes\./, '... under what can be done here';

    # Each detail by its name.
    my sub details () { return { main_of($t)->find('dt')->map( sub { words_of($_) => words_of( $_->next ) } )->each } }
    my $AGAIN = 'To sell it again, publish a new version of it.';
    my $ANEW  = 'To sell it again, publish it as a new offer.';
    my $KEEPS = 'Nobody new can accept it. Whoever holds it keeps what they have.';

    my $room  = resource($db);
    my $offer = offer_for( $db, 'Kiln <b>hours</b>', $room->id, price_cents => 4550, payment_plans => [ { id => 'pay', kind => 'one_time' }, { id => 'share', kind => 'percentage_of_sales', fraction => '0.025' } ],
        policies => { refund => { kind => 'none', approval => 'required' } } );
    held_by( $db, $offer, 2 );
    to_confirm( $t, $host, $offer );
    is_deeply details(), { Price => '$45.50, or 2.5% of each sale', 'What is sold' => $room->name,
        Refunds => 'Sales are final. Refunds are reviewed by the tenant before they are made.', 'Who holds it' => '2 now' }, 'price, what is sold, the refund rule and how many hold it';
    is words_of( main_of($t)->at('h2') ), 'Kiln <b>hours</b>', 'the name, whose marks are text';
    like said($t), qr/\Q$KEEPS $AGAIN\E Take it off sale/, 'what it means stands before the button';
    is_deeply button_of($t), ['Take it off sale'], '... which is the only one';

    # Off sale and held: no button.
    $offer->take_off_sale($db);
    my ($held) = Registry::DAO::Entitlement->find( $db, { offer_id => $offer->id } );
    $held->end( $db, 'refunded', 're_1' );
    to_confirm( $t, $host, $offer );
    is details()->{'Who holds it'}, '1 now, and 2 in all', 'one of the two has ended';
    like said($t), qr/Somebody holds or held this offer, and their record points at its terms\. It stays, off sale\. \Q$AGAIN\E/, 'why it cannot be removed, and how to sell it again';
    is_deeply button_of($t), [], '... without a button';

    # Several sessions, which offer-publishing cannot make a version of.
    my @sessions = map { scalar make_session( $db, name => "Week $_" ) } 1 .. 7;
    my $set      = offer_for( $db, 'Summer', undef, resource_ids => [ map { $_->id } @sessions ], payment_plans => [ instalment_plan() ],
        price_cents => 30000, policies => { refund => { kind => 'full_until_cutoff', cutoff_hours => 48 }, missed_payment => { kind => 'end' } } );
    to_confirm( $t, $host, $set );
    is details()->{Price}, '$300 in 3 monthly payments', 'a price in parts';
    is details()->{Refunds}, 'Full refund up to 48 hours before.', 'the refund rule in words';
    is details()->{'Who holds it'}, 'Nobody, now or before', 'that nobody holds it';
    like details()->{'What is sold'}, qr/\A(?:Week \d, 2027-06-07 to 2027-06-09(?:; )?){5} and 2 more\z/, 'five of the sessions, and how many more';
    like said($t), qr/\Q$KEEPS $ANEW\E Take it off sale/, 'it can be sold again as a new offer only';

    # A class, on sale and then off, when it can be removed: after that there is no version to make.
    my $class  = Test::Registry::Fixtures::create_project( $db, { name => 'Hand building', slug => 'hand-building' } );
    my $nights = offer_for( $db, 'Nights', undef, class_project_id => $class->id );
    $nights->take_off_sale($db);
    to_confirm( $t, $host, $nights );
    is details()->{'What is sold'}, 'Every date of Hand building', 'a class by its name';
    like said($t), qr/Nobody new can accept it\. Removing it takes it out of your lists for good\. \Q$ANEW\E Remove this offer/, 'what removing means';

    # One with allowances.
    my $rich = offer_for( $db, 'Rich', $room->id, policies => { refund => { kind => 'none' }, allowances => [ { resource => $room->name, units => 5 } ] } );
    to_confirm( $t, $host, $rich );
    like said($t), qr/\Q$KEEPS $ANEW\E/, 'nor can one with allowances have a new version';
};

subtest 'only an admin of this tenant gets in' => sub {
    my ( $db, $host ) = ( $in{clayhouse}, $host{clayhouse} );
    my $offer = offer( $db, 'Guarded' );
    my $own   = client( $admin{clayhouse} );
    to_confirm( $own, $host, $offer );
    my $page = $own->tx->req->url->path->to_string;

    my %others = ( staff => $user{'tenant staff'}, 'a parent' => $user{'tenant parent'}, 'the admin of another tenant' => $kiln_admin, 'a visitor' => undef );
    for my $who ( sort keys %others ) {
        my $t = client( $others{$who} );
        for my $path ( '/offer-withdrawal', $page ) {
            $t->get_ok( $path => { Host => $host } );
            ok $t->tx->res->code != 200, "$who: no GET of $path" or diag $t->tx->res->code;
            unlike $t->tx->res->body, qr/Guarded|Take it off sale/, '... and nothing of the offer';
            $t->post_ok( $path => { Host => $host } => form => { action => 'off_sale', offer => $offer->id } );
            ok $t->tx->res->code != 200, "$who: no POST to $path" or diag $t->tx->res->code;
            unlike $t->tx->res->headers->location // '', qr/offer-withdrawal/, '... and no run to go on with';
        }
    }
    my $staff = client( $user{'tenant staff'} );
    $staff->get_ok( '/offer-publishing' => { Host => $host } );
    unlike $staff->tx->res->body, qr/Take back an offer/, 'staff see no button';
    is $offer->state($db), 'on_sale', 'the offer is on sale';

    # The steps, whoever brought a run to them.
    my $workflow = Registry::DAO::Workflow->find( $db, { slug => 'offer-withdrawal' } );
    for my $who ( 'staff', 'the admin of another tenant', 'a visitor' ) {
        my $run  = $workflow->new_run($db);
        my $id   = $others{$who} && $others{$who}->id;
        my %step = map { $_ => $workflow->get_step( $db, { slug => $_ } ) } qw( choose confirm );
        $run->update_data( $db, { user => { id => $id }, offer_to_take_back => $offer->id } );
        is_deeply $step{$_}->process( $db, { action => $_ eq 'choose' ? 'choose' : 'off_sale', offer => $offer->id }, $run )->{errors},
            ['Only an administrator of this tenant can take back an offer'], "$who: the step $_ refuses" for qw( choose confirm );
        unlike Mojo::JSON::encode_json( [ map { $_->prepare_template_data( $db, $run ) } values %step ] ), qr/Guarded/, '... and prepares nothing of the offer';
    }
    is $offer->state($db), 'on_sale', 'it is still on sale';
};

subtest 'an offer of another tenant cannot be chosen' => sub {
    my $theirs = offer( $in{kilnyard}, 'Theirs alone' );
    my ( $t, $host, $db ) = ( client( $admin{clayhouse} ), $host{clayhouse}, $in{clayhouse} );
    my ($bookkeeping) = grep { !defined $_->removed_at && $_->why_not_taken_back($db) } Registry::DAO::Offer->find( $db, {} );
    my $gone = offer( $db, 'Gone' );
    $_->($db) for sub { $gone->take_off_sale(@_) }, sub { $gone->remove(@_) };

    for ( [ $theirs->id, 'that of another tenant' ], [ $SOLO_OFFER_ID, q{the platform's} ], [ $gone->id, 'one that was removed' ], [ 'no-uuid', 'what is no id' ], [ '', 'none' ],
        $bookkeeping ? [ $bookkeeping->id, 'one to the tenant itself' ] : () ) {
        my ( $id, $what ) = $_->@*;
        to_list( $t, $host );
        unlike said($t), qr/Theirs alone/, 'the list has no offer of another tenant';
        press( $t, $host, offer => $id )->status_is( 200, "$what is refused on the page itself" );
        is main_of($t)->find('small.error')->map('text')->join('|'), 'Choose one of your offers', '... beside the list';
        like words_of( main_of($t)->at('[role=alert]') ), qr/Choose one of your offers/, '... and above it';
        unlike $t->tx->res->body, qr/Theirs alone/, '... with nothing of it';
        ok main_of($t)->find('input[type=radio]')->size, '... and the list is there to choose from';
    }

    # Nor by the names that only the server sets.
    to_list( $t, $host );
    press( $t, $host, offer => $theirs->id, offer_to_take_back => $theirs->id, 'taken_back[name]' => 'planted' );
    my ($run) = Registry::DAO::WorkflowRun->find( $db, { workflow_id => Registry::DAO::Workflow->find( $db, { slug => 'offer-withdrawal' } )->id } );
    ok !exists $run->data->{$_}, "nothing sent is kept as $_" for qw( offer_to_take_back taken_back offer );
    is $theirs->state( $in{kilnyard} ), 'on_sale', 'their offer is as it was';
};

subtest 'Solo has no button and a posted one is refused' => sub {
    my ( $t, $host ) = ( client( $admin{registry} ), $host{registry} );
    my $solo = Registry::DAO::Offer->find( $rdb, { id => $SOLO_OFFER_ID } );
    my $why  = 'Every new tenant accepts this offer, so it stays on sale.';
    to_confirm( $t, $host, $solo );
    is words_of( main_of($t)->at('h2') ), $solo->name, 'the page of Solo';
    like said($t), qr/\Q$why\E/, '... says why it stays';
    unlike said($t), qr/To sell it again|run:/, '... and nothing of selling it again, or in the words of a program';
    like said($t), qr/payment processing.* pages of Registry/, '... with what it sells';
    ok !main_of($t)->at('offer-take-back form'), '... without a button';
    my $page = $t->tx->req->url->path->to_string;
    for my $action (qw( off_sale remove )) {
        $t->post_ok( $page => { Host => $host } => form => { action => $action } )->status_is( 200, "a posted $action" );
        like words_of( main_of($t)->at('[role=alert]') ), qr/\Q$why\E/, '... is refused, and says why';
        is_deeply [ $solo->state($rdb), is_removed( $rdb, $solo ) ? 1 : 0 ], [ 'on_sale', 0 ], '... so Solo is on sale';
    }
};

subtest 'a second press changes nothing more' => sub {
    my ( $t, $host, $db ) = ( client( $admin{clayhouse} ), $host{clayhouse}, $in{clayhouse} );
    my $row = sub ($offer) { return $db->query( q{SELECT o.removed_at, v.superseded_at FROM offers o JOIN offer_versions v ON v.offer_id = o.id WHERE o.id = ? ORDER BY v.version}, $offer->id )->arrays->to_array };

    my $offer = offer( $db, 'Twice' );
    to_confirm( $t, $host, $offer );
    my $page = $t->tx->req->url->path->to_string;
    press( $t, $host );
    follow( $t, $host, 'it is taken off sale' );
    my $after = $row->($offer);
    $t->get_ok( $page => { Host => $host } )->status_is( 200, 'Back' );
    like said($t), qr/You have done this\. To take back more, choose from the list again\./, '... says that it was done';
    ok !main_of($t)->at('offer-take-back form'), '... and has no button, though the offer could be removed now';
    for my $action (qw( off_sale remove )) {
        $t->post_ok( $page => { Host => $host } => form => { action => $action } )->status_is( 200, "$action from a page that the browser kept" );
        like said($t), qr/already saved\. Sending it again changed nothing\./, '... is told so';
        is_deeply $row->($offer), $after, '... and it is so';
    }

    # Changed by somebody else while the page is open.
    $offer = offer( $db, 'Meanwhile' );
    to_confirm( $t, $host, $offer );
    $offer->take_off_sale($db);
    $after = $row->($offer);
    press( $t, $host );
    follow( $t, $host, 'what was done meanwhile is taken as done' );
    is_deeply $row->($offer), $after, '... and changes nothing more';

    to_confirm( $t, $host, $offer );
    is_deeply button_of($t), ['Remove this offer'], 'a page with the button to remove it';
    $offer->draft( $db, offer_terms( $offer->newest_published($db)->resource_id ) )->publish($db);
    press( $t, $host )->status_is( 200, 'somebody put it back on sale' );
    like words_of( main_of($t)->at('[role=alert]') ), qr/Take it off sale first\./, '... so it is not removed';
    is_deeply button_of($t), ['Take it off sale'], '... and the page has the button that is possible now';
    ok !is_removed( $db, $offer ), '... and it is there';

    held_by( $db, $offer, 1 );
    $offer->take_off_sale($db);
    $t->get_ok( $t->tx->req->url->path->to_string => { Host => $host } );
    is_deeply button_of($t), [], 'read again, it has none once somebody holds it';

    # Two pages that are open keep the offer each was opened for.
    my ( $first, $second ) = map { offer( $db, $_ ) } qw( First Second );
    to_list( $t, $host );
    my $list = main_of($t)->at('form')->{action};
    my @confirm = map {
        $t->post_ok( $list => { Host => $host } => form => { action => 'choose', offer => $_->id } );
        # The second time the run has gone on, so a choice begins one of its own.
        follow( $t, $host, 'chosen from the list that is still open' );
        $t->tx->req->url->path->to_string;
    } $first, $second;
    isnt $confirm[0], $confirm[1], 'each choice has a page of its own';
    $t->post_ok( $confirm[0] => { Host => $host } => form => { action => 'off_sale' } )->status_is(302);
    is_deeply [ map { $_->state($db) } $first, $second ], [ 'off_sale', 'on_sale' ], 'the button of the first page takes the first';

    $t->get_ok( $confirm[1] => { Host => $host } )->status_is(200);
    my $form = main_of($t)->at('form')->{action};
    for my $sent ( {}, { action => 'sell' }, { 'action[x]' => 'off_sale' } ) {
        $t->post_ok( $form => { Host => $host } => form => $sent )->status_is(200);
        like words_of( main_of($t)->at('[role=alert]') ), qr/Press the button to take the offer back/, 'a form without a button does nothing, and says so';
    }
    is $second->state($db), 'on_sale', '... so the second is on sale';
};

subtest 'a tenant on Solo has the workflow after the sweep' => sub {
    # As before this release: on Solo, and without a copy.
    my ( $tenant, $admin ) = another_tenant('before');
    my ($lapsed) = another_tenant('lapsed');
    my $gone     = 'DELETE FROM %s.%s WHERE %s = (SELECT id FROM %1$s.workflows WHERE slug = \'offer-withdrawal\')';
    my $t        = client($admin);
    # An application that starts sweeps at its first request, so that is behind us.
    $t->get_ok( '/' => { Host => 'before.localhost' } );
    for my $slug (qw( before lapsed )) {
        $rdb->query( sprintf $gone, $slug, 'workflow_steps', 'workflow_id' );
        $rdb->query( sprintf $gone, $slug, 'workflows',      'id' );
    }
    $rdb->query( q{UPDATE registry.entitlements SET state = 'refunded', ended_at = now(), ended_reason = 'x', in_effect = tstzrange(lower(in_effect), now()) WHERE holder_tenant_id = ?}, $lapsed->id );
    my $copies = sub ($slug) { return $rdb->query( qq{SELECT w.id, w.authored_by, w.disabled_at, array_agg(s.slug ORDER BY s.slug) AS steps
        FROM $slug.workflows w JOIN $slug.workflow_steps s ON s.workflow_id = w.id WHERE w.slug = 'offer-withdrawal' GROUP BY w.id} )->hashes->to_array };
    is_deeply $copies->('before'), [], 'the tenant has no copy';
    $t->get_ok( '/offer-publishing' => { Host => 'before.localhost' } )->status_is(200);
    unlike said($t), qr/Take back an offer/, '... and Payments no button that leads nowhere';

    Registry::DAO::Tenant->reconcile_granted_workflows($rdb);
    my $copy = $copies->('before');
    is scalar $copy->@*, 1, 'after the sweep it has one';
    is_deeply [ $copy->[0]->@{qw( authored_by disabled_at steps )} ], [ 'registry', undef, [qw( choose complete confirm )] ], q{... which is Registry's, is enabled and has its three steps};
    to_list( $t, 'before.localhost' );
    like said($t), qr/You have no offers yet/, 'its admin gets from Payments to the list';
    is_deeply $copies->('lapsed'), [], 'a tenant whose right has ended gets none';

    Registry::DAO::Tenant->reconcile_granted_workflows($rdb);
    is_deeply [ $copies->('before'), $copies->('lapsed') ], [ $copy, [] ], 'a second sweep changes nothing';
};

subtest 'publishing says that an offer is off sale' => sub {
    my ( $t, $host, $db ) = ( client( $admin{clayhouse} ), $host{clayhouse}, $in{clayhouse} );
    my $room = resource($db);
    my %answers = ( 'offer-price' => { price_cents => 2000, currency => 'usd', units_per_acceptance => 1, per_booking_cap => 1 } );
    my %offer = map {
        $_ => Registry::DAO::Offer->find( $db, { id => publish_offer( $dao, 'clayhouse', $admin{clayhouse}, { %answers, 'offer-basics' => { resource_id => $room->id, offer_name => $_ } } )->offer_id } )
    } qw( Shown Resting Removed );
    $offer{$_}->take_off_sale($db) for qw( Resting Removed );
    $offer{Removed}->remove($db);

    # Walks offer-publishing for $offer up to its last page, and gives what the list of offers said.
    my sub review ($offer) {
        $t->post_ok( '/offer-publishing' => { Host => $host } => form => {} );
        follow( $t, $host, 'a run of offer-publishing' );
        my $list;
        my %answer = ( resource => { resource_mode => 'existing' }, 'offer-basics' => { resource_id => $room->id, offer_id => $offer->id }, %answers,
            'one-time-payment' => { one_time => 'offered' }, 'percentage-of-sales-payment' => { percentage_of_sales => 'declined' }, 'refund-policy' => { refund => 'none' },
            'change-policy' => { change => 'none' }, 'use-policy' => { use => 'none' }, 'expiry-policy' => { expiry => 'never' } );
        while ( my $sent = $answer{ $t->tx->req->url->path->parts->[-1] } ) {
            $list = main_of($t)->find('input[name=offer_id] + label')->map( sub { words_of($_) } )->to_array if exists $sent->{offer_id};
            press( $t, $host, $sent->%* );
            follow( $t, $host, 'the next page' );
        }
        return $list;
    }
    my $PUTS_BACK = qr/This offer is off sale now\. Publishing puts it back on sale\./;

    my $list = review( $offer{Resting} );
    ok +( grep { $_ eq 'A new version of Resting (off sale)' } $list->@* ), 'the list marks the one off sale' or diag explain $list;
    ok +( grep { $_ eq 'A new version of Shown' } $list->@* ), '... and not the one on sale';
    ok !( grep {/Removed/} $list->@* ), '... and has not the one that was removed';
    like said($t), $PUTS_BACK, 'the page before publishing says that it goes back on sale';
    is $offer{Resting}->state($db), 'off_sale', '... which it is not yet';
    press( $t, $host );
    is $offer{Resting}->state($db), 'on_sale', 'published, it is';

    review( $offer{Shown} );
    like said($t), qr/Shown/, 'the same page of one on sale';
    unlike said($t), qr/off sale|back on sale/, '... says nothing of it';
};

$_->disconnect for values %in;
done_testing;
