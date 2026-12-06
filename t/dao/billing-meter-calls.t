#!/usr/bin/env perl
# ABOUTME: Checks the request shape of the Billing Meters calls (method, path, form, headers) without the network.
# ABOUTME: Same start_p capture as payment-idempotency.t; the live fields are pinned by t/stripe-live/billing-meter-api.t.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Registry::Service::Stripe;
use Mojo::Promise;
use Mojo::Transaction::HTTP;

my $svc = Registry::Service::Stripe->new( api_key => 'sk_test_fake_meters', stripe_account => 'acct_bound' );

my $captured;
no warnings 'redefine';
local *Mojo::UserAgent::start_p = sub ( $self, $tx ) {
    $captured = $tx;
    my $r = Mojo::Transaction::HTTP->new;
    $r->res->code(200);
    $r->res->body('{"id":"ok"}');
    return Mojo::Promise->resolve($r);
};
local *Mojo::UserAgent::get_p = sub ( $self, $url, $headers ) {
    $captured = { url => $url, headers => $headers };
    my $r = Mojo::Transaction::HTTP->new;
    $r->res->code(200);
    $r->res->body('{"id":"ok"}');
    return Mojo::Promise->resolve($r);
};

for my $case (
    [ create_billing_meter_async => [ { event_name => 'e', _idempotency_key => 'k1' } ], POST => 'billing/meters',       'k1' ],
    [ create_meter_event_async   => [ { event_name => 'e', identifier => 'i', _idempotency_key => 'k2' } ], POST => 'billing/meter_events', 'k2' ],
) {
    my ( $m, $args, $verb, $path, $key ) = @$case;
    $captured = undef;
    $svc->$m(@$args)->wait;
    is $captured->req->method, $verb, "$m: $verb";
    is $captured->req->url->path, "/v1/$path", "$m: $path";
    is $captured->req->headers->header('Idempotency-Key'), $key, "$m: idempotency key is a header";
    ok !defined $captured->req->body_params->param('_idempotency_key'), "$m: key not in the form";
    ok !defined $captured->req->headers->header('Stripe-Account'), "$m: platform call omits Stripe-Account";
}

# A price created by a sweep is keyed, so a retry never makes a second.
$captured = undef;
$svc->create_price_async( { unit_amount => 0, _idempotency_key => 'k3' } )->wait;
is $captured->req->url->path, '/v1/prices', 'create_price_async: prices';
is $captured->req->headers->header('Idempotency-Key'), 'k3', 'create_price_async: idempotency key is a header';
ok !defined $captured->req->body_params->param('_idempotency_key'), 'create_price_async: key not in the form';
is $captured->req->body_params->param('unit_amount'), 0, 'create_price_async: the rest is sent';

for my $case (
    [ list_billing_meters_async => [ { status => 'active' } ], 'billing/meters' ],
    [ meter_event_summaries_async => [ 'mtr_1', { customer => 'cus_1' } ], 'billing/meters/mtr_1/event_summaries' ],
) {
    my ( $m, $args, $path ) = @$case;
    $captured = undef;
    $svc->$m(@$args)->wait;
    is $captured->{url}->path, "/v1/$path", "$m: GET $path";
    ok !defined $captured->{headers}{'Stripe-Account'}, "$m: platform call omits Stripe-Account";
}

for my $bad ( '', 'cus_1', 'mtr_1/../x', "mtr_1\n", undef ) {
    eval { $svc->meter_event_summaries_async( $bad, {} ) };
    like $@, qr/meter id/, 'meter_event_summaries_async refuses ' . ( $bad // 'undef' ) =~ s/\n/\\n/r;
}

# The customer and subscription a metered holder gets are keyed too, on the account the client is bound to.
for my $case (
    [ create_customer_async     => [ { name => 'n', _idempotency_key => 'k4' } ],               POST   => 'customers',          'k4' ],
    [ create_subscription_async => [ { customer => 'cus_1', _idempotency_key => 'k5' } ],        POST   => 'subscriptions',      'k5' ],
    [ cancel_subscription_async => [ 'sub_1', { _idempotency_key => 'k6' } ],                    DELETE => 'subscriptions/sub_1', 'k6' ],
) {
    my ( $m, $args, $verb, $path, $key ) = @$case;
    $captured = undef;
    $svc->$m(@$args)->wait;
    is $captured->req->method, $verb, "$m: $verb";
    is $captured->req->url->path, "/v1/$path", "$m: $path";
    is $captured->req->headers->header('Idempotency-Key'), $key, "$m: idempotency key is a header";
    ok !defined $captured->req->body_params->param('_idempotency_key'), "$m: key not in the form";
    is $captured->req->headers->header('Stripe-Account'), 'acct_bound', "$m: sent for the bound account";
}

done_testing;
