#!/usr/bin/env perl
# ABOUTME: /offer-publishing is the payments page: the Stripe account's status with its actions, the tenant's published offers,
# ABOUTME: and "Publish an offer", which starts the run. /admin/billing redirects there; Stripe is faked only on its wire.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use experimental qw(signatures);
use lib qw(lib t/lib);

use Test::More;
use Mojo::JSON qw( encode_json );
use Mojo::Promise;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows );
use Test::Registry::Offers qw( offer_terms );
use Test::Registry::SoloVersion qw( accept_solo );
use Registry::DAO;
use Registry::DAO::Offer;
use Registry::DAO::Resource;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::Service::Stripe;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $NOT_INCLUDED = 'This workflow is not included in your plan.';
my $UNREACHABLE  = 'Stripe could not be reached';

# A provisioned tenant holding Solo, with one member per role named, each copied into its schema.
sub tenant_with ( $slug, @roles ) {
    my $tenant = Registry::DAO::Tenant->provision( $db, { name => "Tenant $slug", slug => $slug, users => [] } );
    my $solo   = accept_solo( $db, $tenant );
    my %member;
    for my $role (@roles) {
        my $user = Registry::DAO::User->create( $db, {
            username => "${slug}_$role", name => "\u$role of \u$slug", user_type => $role,
            email => "${slug}_$role\@payments.test",
        } );
        $tenant->add_user( $db, $user, 0, $role );
        $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $slug, $user->id );
        $member{$role} = $user;
    }
    return { tenant => $tenant, slug => $slug, solo => $solo->{entitlement}, host => { Host => "$slug.localhost" },
             tdb => $dao->connect_schema($slug)->db, %member };
}

sub app_as ( $user = undef ) {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    authenticate_as( $t, $user ) if $user;
    return $t;
}

sub runs ($s) {
    $s->{tdb}->query( q{SELECT count(*) FROM workflow_runs r JOIN workflows w ON w.id = r.workflow_id
                        WHERE w.slug = 'offer-publishing'} )->array->[0];
}

# The tenant row's Stripe columns, as the registry schema holds them.
sub account ($s) {
    $db->query( q{SELECT stripe_connect_account_id, stripe_charges_enabled, stripe_details_submitted
                    FROM registry.tenants WHERE slug = ?}, $s->{slug} )->hash;
}

sub set_account ( $s, $id, $ready = 0 ) {
    $db->query( q{UPDATE registry.tenants SET stripe_connect_account_id = ?, stripe_charges_enabled = ?,
                    stripe_details_submitted = ? WHERE slug = ?}, $id, $ready ? 1 : 0, $ready ? 1 : 0, $s->{slug} );
}

# A published offer named $name in $s's schema.
sub offer_in ( $s, $name ) {
    my $resource = Registry::DAO::Resource->create( $s->{tdb}, { name => "$name seats", kind => 'unbounded' } );
    Registry::DAO::Offer->create( $s->{tdb}, { name => $name } )->draft( $s->{tdb}, offer_terms( $resource->id ) )
        ->publish( $s->{tdb} );
}

# Stripe's wire, for Mojo::UserAgent::start_p: each request to Stripe is recorded in @$seen as
# "METHOD /path", and answered by $answer->($tx) as JSON, or, with no $answer, never reached.
sub stripe_wire ( $seen, $answer = undef ) {
    my $real = \&Mojo::UserAgent::start_p;
    return sub ( $ua, $tx ) {
        return $real->( $ua, $tx ) unless $tx->req->url->host eq 'api.stripe.com';
        push @$seen, $tx->req->method . ' ' . $tx->req->url->path;
        if ($answer) {
            $tx->res->code(200);
            $tx->res->headers->content_type('application/json');
            $tx->res->body( encode_json( $answer->($tx) ) );
        }
        else {
            $tx->res->error( { message => 'Connection refused' } );
        }
        return Mojo::Promise->resolve($tx);
    };
}

my $acme  = tenant_with( 'pay_acme',  qw( admin staff parent student ) );
my $other = tenant_with( 'pay_other', qw( admin staff ) );
offer_in( $acme,  'Acme wheel night' );
offer_in( $other, 'Other glaze class' );

subtest 'admin sees payments and Publish an offer starts the run' => sub {
    my @seen;
    no warnings 'redefine';
    local *Mojo::UserAgent::start_p = stripe_wire( \@seen );

    my $t = app_as( $acme->{admin} );
    $t->get_ok( '/offer-publishing' => $acme->{host} )->status_is(200)
      ->element_exists( 'section[data-account-status]', 'the account status' )
      ->content_like( qr/Set up payments/, 'with its connect action' )
      ->element_exists( 'form[action$="/admin/billing/connect"]', 'which posts to the connect route' )
      ->element_exists( 'table[data-offers]', 'the published offers' )
      ->content_like( qr/Acme wheel night/, 'listing the tenant\'s offer' );
    is_deeply \@seen, [], 'the page asks Stripe nothing';

    my $form = $t->tx->res->dom->at('form[action]');
    like $form->at('button')->text, qr/Publish an offer/, 'the first form offers "Publish an offer"';
    my $before = runs($acme);
    $t->post_ok( $form->{action} => $acme->{host} => form => {} )->status_is(302)
      ->header_like( Location => qr{\A/offer-publishing/[0-9a-f-]{36}/resource\z}, 'onto the run' );
    is runs($acme), $before + 1, 'which starts one run';
    $t->get_ok( $t->tx->res->headers->location => $acme->{host} )->status_is(200)
      ->element_exists( '#workflow-content input[name="resource_mode"]', 'at its first screen' );
};

subtest 'the account status follows the tenant row' => sub {
    my $t = app_as( $acme->{admin} );
    set_account( $acme, 'acct_pay_acme_half' );
    $t->get_ok( '/offer-publishing' => $acme->{host} )->status_is(200)
      ->content_like( qr/Stripe still needs something from you/, 'an unfinished account reads as unfinished' )
      ->element_exists( 'a[href$="/admin/billing/refresh"]', 'with a fresh onboarding link' );
    set_account( $acme, 'acct_pay_acme_half', 1 );
    $t->get_ok( '/offer-publishing' => $acme->{host} )->status_is(200)
      ->content_like( qr/You can take payments/, 'an approved one as ready' );
    set_account( $acme, undef );
};

subtest '/admin/billing redirects to /offer-publishing' => sub {
    app_as( $acme->{admin} )->get_ok( '/admin/billing' => $acme->{host} )->status_is(302)
      ->header_is( Location => '/offer-publishing' );
};

subtest 'billing return returns to /offer-publishing' => sub {
    set_account( $acme, 'acct_pay_acme_back' );
    my @seen;
    no warnings 'redefine';
    local *Mojo::UserAgent::start_p = stripe_wire( \@seen,
        sub ($tx) { +{ id => 'acct_pay_acme_back', charges_enabled => \1, details_submitted => \1 } } );

    my $t = app_as( $acme->{admin} );
    $t->get_ok( '/admin/billing/return' => $acme->{host} )->status_is(302)
      ->header_is( Location => '/offer-publishing' );
    is_deeply \@seen, ['GET /v1/accounts/acct_pay_acme_back'], 'having read the account from Stripe';
    ok account($acme)->{stripe_charges_enabled}, 'and mirrored what Stripe said';
    $t->get_ok( '/offer-publishing' => $acme->{host} )->status_is(200)
      ->content_like( qr/You can take payments/, 'which the page then reports' );
    set_account( $acme, undef );
};

subtest 'non-admins cannot start offer publishing' => sub {
    my $before = runs($acme);
    for my $role (qw( staff parent student )) {
        my $t = app_as( $acme->{$role} );
        $t->get_ok( '/offer-publishing' => $acme->{host} )->status_is( 403, "$role is refused the page" )
          ->content_unlike( qr/Acme wheel night/, 'and sees no offer' );
        $t->post_ok( '/offer-publishing' => $acme->{host} => form => {} )->status_is( 403, "$role is refused the start" )
          ->content_unlike( qr/CSRF token validation failed/, 'by role, not for a missing token' );
    }
    my $t = app_as();
    $t->get_ok( '/offer-publishing' => $acme->{host} )->status_is( 302, 'anonymous is sent to sign in' )
      ->header_like( Location => qr{/auth/login\z} );
    $t->post_ok( '/offer-publishing' => $acme->{host} => form => {} )->status_is( 302, 'and so is an anonymous start' )
      ->header_like( Location => qr{/auth/login\z} );
    is runs($acme), $before, 'no run is created';
};

subtest 'stripe unavailable still renders' => sub {
    set_account( $acme, 'acct_pay_acme_down' );
    my $stored = account($acme);
    my @seen;
    no warnings 'redefine';
    local *Mojo::UserAgent::start_p = stripe_wire( \@seen );

    my $t = app_as( $acme->{admin} );
    $t->get_ok( '/admin/billing/return' => $acme->{host} )->status_is(302)
      ->header_is( Location => '/offer-publishing', 'an unanswered read returns to the page' );
    ok scalar @seen, 'after trying Stripe';
    is_deeply account($acme), $stored, 'and leaves the account as it was';
    $t->get_ok( '/offer-publishing' => $acme->{host} )->status_is( 200, 'which renders, not a 500' )
      ->element_exists( 'section[data-account-status] .alert-error', 'with an account-status error' )
      ->content_like( qr/\Q$UNREACHABLE\E/, 'saying Stripe could not be reached' )
      ->content_like( qr/Stripe still needs something from you/, 'beside the status as recorded' )
      ->content_like( qr/Acme wheel night/, 'and the offers list' );

    $t->post_ok( '/admin/billing/connect' => $acme->{host} => form => {} )->status_is(302)
      ->header_is( Location => '/offer-publishing', 'a connect Stripe does not answer returns too' );
    $t->get_ok( '/offer-publishing' => $acme->{host} )->status_is(200)
      ->content_like( qr/\Q$UNREACHABLE\E/ )->content_like( qr/Acme wheel night/ );

    {
        local $ENV{STRIPE_SECRET_KEY};
        delete $ENV{STRIPE_SECRET_KEY};
        $t->get_ok( '/offer-publishing' => $acme->{host} )->status_is( 200, 'with no Stripe key the page still renders' )
          ->content_like( qr/Acme wheel night/ );
        $t->post_ok( '/admin/billing/connect' => $acme->{host} => form => {} )->status_is(302)
          ->header_is( Location => '/offer-publishing' );
        $t->get_ok( '/offer-publishing' => $acme->{host} )->status_is(200)
          ->content_like( qr/Payments are not configured on this server yet/, 'and says why connect cannot work' );
    }
    set_account( $acme, undef );
};

subtest 'no connected account' => sub {
    my @seen;
    no warnings 'redefine';
    local *Mojo::UserAgent::start_p = stripe_wire( \@seen );

    my $t = app_as( $acme->{admin} );
    $t->get_ok( '/offer-publishing' => $acme->{host} )->status_is(200)
      ->content_like( qr/Set up payments/, 'Connect is offered' )
      ->content_unlike( qr/You can take payments/, 'and the page does not claim payments work' );
    $t->get_ok( '/admin/billing/refresh' => $acme->{host} )->status_is( 302, 'refresh does not error' )
      ->header_is( Location => '/offer-publishing' );
    $t->get_ok( '/admin/billing/return' => $acme->{host} )->status_is( 302, 'nor does return' )
      ->header_is( Location => '/offer-publishing' );
    is_deeply \@seen, [], 'and neither asks Stripe anything';
    $t->get_ok( '/offer-publishing' => $acme->{host} )->status_is(200)
      ->element_exists_not( '.alert-error', 'with no error to show' );
    is account($acme)->{stripe_connect_account_id}, undef, 'no account is made by either';
};

subtest 'offers stay within the tenant' => sub {
    set_account( $other, 'acct_pay_other_ready', 1 );

    my $t = app_as( $acme->{admin} );
    $t->get_ok( '/offer-publishing' => $acme->{host} )->status_is(200)
      ->content_like( qr/Acme wheel night/ )
      ->content_unlike( qr/Other glaze class/, "acme's page lists no offer of the other tenant's" )
      ->content_unlike( qr/You can take payments/, "nor reports its account" )
      ->content_unlike( qr/acct_pay_other_ready/, 'nor names it' );

    $t = app_as( $other->{admin} );
    $t->get_ok( '/offer-publishing' => $other->{host} )->status_is(200)
      ->content_like( qr/Other glaze class/ )->content_like( qr/You can take payments/ )
      ->content_unlike( qr/Acme wheel night/, "and the other's lists none of acme's" );
    $t->get_ok( '/offer-publishing' => $acme->{host} )->status_is( 403, "other's admin is refused acme's page" )
      ->content_unlike( qr/Acme wheel night/ );
    set_account( $other, undef );
};

subtest 'billing return is not open' => sub {
    my $foreign = 'acct_pay_other_foreign';
    set_account( $other, $foreign, 1 );
    my @seen;
    no warnings 'redefine';
    # Stripe says the foreign account is ready and acme's is not: only a read of acme's own changes nothing.
    local *Mojo::UserAgent::start_p = stripe_wire( \@seen, sub ($tx) {
        my ($id) = $tx->req->url->path =~ m{/accounts/(\w+)};
        my $ready = $id eq $foreign ? \1 : \0;
        +{ id => $id, charges_enabled => $ready, details_submitted => $ready };
    } );
    my $forged = "account=$foreign&account_id=$foreign&stripe_connect_account_id=$foreign"
        . '&return=//evil.example&redirect=https://evil.example/x&return_url=https://evil.example/y';

    my $t = app_as( $acme->{admin} );
    $t->get_ok( "/admin/billing/return?$forged" => $acme->{host} )->status_is(302)
      ->header_is( Location => '/offer-publishing', 'with no account, a forged return goes only to the page' );
    is_deeply \@seen, [], 'asking Stripe about nothing';
    is account($acme)->{stripe_connect_account_id}, undef, 'and taking no account id from the request';

    set_account( $acme, 'acct_pay_acme_own' );
    my $before = account($acme);
    $t->get_ok( "/admin/billing/return?$forged" => $acme->{host} )->status_is(302)
      ->header_is( Location => '/offer-publishing', 'with one, it goes only to the page' );
    is_deeply \@seen, ['GET /v1/accounts/acct_pay_acme_own'], 'reading only its own account';
    is_deeply account($acme), $before, 'so no account state changes';

    $t->get_ok( '/admin/billing/return' => { %{ $acme->{host} }, 'X-Forwarded-Host' => 'evil.example', 'X-Forwarded-Proto' => 'https' } )
      ->status_is(302)->header_is( Location => '/offer-publishing', 'nor does a spoofed host move it' );
    $t->get_ok( "/admin/billing?$forged" => $acme->{host} )->status_is(302)
      ->header_is( Location => '/offer-publishing', 'and /admin/billing is as fixed' );
    set_account( $acme, undef );
    set_account( $other, undef );
};

subtest 'landing creates and alters no run' => sub {
    my $t = app_as( $acme->{admin} );
    $t->get_ok( '/offer-publishing' => $acme->{host} )->status_is(200);
    $t->post_ok( $t->tx->res->dom->at('form[action]')->{action} => $acme->{host} => form => {} )->status_is(302);
    my $resource = $t->tx->res->headers->location;
    my ($run_id) = $resource =~ m{/offer-publishing/([^/]+)/resource\z};
    $t->get_ok( $resource => $acme->{host} )->status_is(200);
    $t->post_ok( $resource => $acme->{host} => form => { resource_mode => 'existing' } )->status_is(302);
    my $next = $t->tx->res->headers->location;
    like $next, qr{/offer-basics\z}, 'an unfinished run, one step in';

    my $snapshot = sub { $acme->{tdb}->query( 'SELECT data, latest_step_id FROM workflow_runs WHERE id = ?', $run_id )->hash };
    my $before   = $snapshot->();
    my $count    = runs($acme);
    $t->get_ok( '/offer-publishing' => $acme->{host} )->status_is(200) for 1, 2;
    app_as( $acme->{staff} )->get_ok( '/offer-publishing' => $acme->{host} )->status_is(403);
    is runs($acme), $count, 'no workflow_runs row is written';
    is_deeply $snapshot->(), $before, 'and the unfinished run is as it was';
    $t->element_exists_not( qq{a[href*="$run_id"]}, 'the page links no unfinished run' );
    $t->get_ok( $next => $acme->{host} )->status_is( 200, 'which its own step URL still resumes' );
};

subtest 'lapsed tenant gets the refusal' => sub {
    my $lapsed = tenant_with( 'pay_lapsed', qw( admin ) );
    offer_in( $lapsed, 'Lapsed kiln hire' );
    app_as( $lapsed->{admin} )->get_ok( '/offer-publishing' => $lapsed->{host} )->status_is( 200, 'served while Solo holds' );

    $lapsed->{solo}->end( $db, 'refunded', 're_payments_lapse_probe' );
    my $t = app_as( $lapsed->{admin} );
    $t->get_ok( '/offer-publishing' => $lapsed->{host} )->status_is( 403, "the gate's refusal, not a 500" )
      ->content_like( qr/\Q$NOT_INCLUDED\E/, 'with the plan copy' )
      ->content_unlike( qr/Lapsed kiln hire/, 'and no offer' );
    $t->get_ok( '/admin/billing' => $lapsed->{host} )->status_is( 302, '/admin/billing still redirects' )
      ->header_is( Location => '/offer-publishing' );
};

done_testing;
