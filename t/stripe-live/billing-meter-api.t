#!/usr/bin/env perl
# ABOUTME: Live spike of the Stripe Billing Meters fields at the pinned API version (plan Task 18).
# ABOUTME: Meter, $0 metered price and subscription, meter event dedupe and summaries; notes record what Stripe answered.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::StripeConnect;
use Test::Registry::Async qw( settle );
use Registry::Service::Stripe;

plan skip_all => 'STRIPE_SECRET_KEY (sk_test_) not set'
    unless Test::Registry::StripeConnect::available();

my $stripe = Registry::Service::Stripe->new( api_key => Test::Registry::StripeConnect::_key() );
my $epoch  = time;
my $event  = "registry_spike_$epoch";
my %made;    # ids to clean up in END

# Stripe's error type is the word after "Stripe " in the croak from _request_async.
sub attempt ($promise) {
    my $r = eval { settle($promise) };
    return ( $r, undef ) if $r;
    return ( undef, "$@" =~ s/\s+\z//r );
}

# 1. Meter create fields.
my $meter = settle( $stripe->create_billing_meter_async( {
    display_name                          => "Registry spike $epoch",
    event_name                            => $event,
    'default_aggregation[formula]'        => 'sum',
    'customer_mapping[type]'              => 'by_id',
    'customer_mapping[event_payload_key]' => 'stripe_customer_id',
    'value_settings[event_payload_key]'   => 'value',
    _idempotency_key                      => "registry-spike-meter-$epoch",
} ) );
$made{meter} = $meter->{id};
subtest '1. meter create fields' => sub {
    like $meter->{id}, qr/^mtr_/, 'meter id';
    is $meter->{status}, 'active', 'meter is active';
    is $meter->{event_name}, $event, 'event_name kept';
    is $meter->{default_aggregation}{formula}, 'sum', 'sum aggregation';
    is $meter->{customer_mapping}{type}, 'by_id', 'customer_mapping type';
    is $meter->{customer_mapping}{event_payload_key}, 'stripe_customer_id', 'customer payload key';
    is $meter->{value_settings}{event_payload_key}, 'value', 'value payload key';
    my $list = settle( $stripe->list_billing_meters_async( { limit => 100 } ) );
    ok( ( grep { $_->{id} eq $meter->{id} } @{ $list->{data} } ), 'list_billing_meters_async finds it' );
};

# 2. Metered price.
my $price = settle( $stripe->create_price_async( {
    currency                    => 'usd',
    unit_amount                 => 0,
    'recurring[interval]'       => 'month',
    'recurring[usage_type]'     => 'metered',
    'recurring[meter]'          => $meter->{id},
    'product_data[name]'        => "Registry spike $epoch",
} ) );
$made{product} = $price->{product};
$made{price}   = $price->{id};
subtest '2. metered price' => sub {
    like $price->{id}, qr/^price_/, 'price id';
    is $price->{unit_amount}, 0, '$0';
    is $price->{recurring}{usage_type}, 'metered', 'metered';
    is $price->{recurring}{meter}, $meter->{id}, 'tied to the meter';
};

# 3. A $0 metered subscription for a customer with no payment method.
my $customer = settle( $stripe->create_customer_async( { 'metadata[purpose]' => 'registry-test-suite' } ) );
$made{customer} = $customer->{id};
subtest '3. $0 metered subscription, no payment method' => sub {
    my %sub = ( customer => $customer->{id}, 'items[0][price]' => $price->{id} );
    my ( $sub, $err ) = attempt( $stripe->create_subscription_async( {%sub} ) );
    my $which = 'a: no extra parameter';
    if ( !$sub || ( $sub->{status} // '' ) ne 'active' ) {
        note 'no extra parameter: ' . ( $err // "status $sub->{status}" );
        push @{ $made{subscriptions} }, $sub->{id} if $sub;
        ( $sub, $err ) = attempt( $stripe->create_subscription_async( { %sub, payment_behavior => 'default_incomplete' } ) );
        $which = 'b: payment_behavior=default_incomplete';
        note "default_incomplete: " . ( $err // "status $sub->{status}" ) if !$sub || $sub->{status} ne 'active';
    }
    push @{ $made{subscriptions} }, $sub->{id} if $sub;
    is $sub && $sub->{status}, 'active', 'subscription is active';
    note "REQUIRED at 2024-12-18.acacia: ($which)";
};

# 4. Meter event fields, duplicate identifier, summaries.
subtest '4. meter events and summaries' => sub {
    my $ts = time;
    my %ev = (
        event_name                  => $event,
        timestamp                   => $ts,
        identifier                  => "spike-$epoch-1",
        'payload[stripe_customer_id]' => $customer->{id},
        'payload[value]'            => 1,
    );
    my $first = settle( $stripe->create_meter_event_async( {%ev} ) );
    is $first->{object}, 'billing.meter_event', 'first event accepted';
    is $first->{identifier}, $ev{identifier}, 'identifier echoed';
    note 'first event response keys: ' . join( ', ', sort keys %$first );

    # Raw call: _request_async croaks away the status code.
    my $tx = Test::Registry::StripeConnect::_ua()->post(
        'https://api.stripe.com/v1/billing/meter_events',
        { Authorization => 'Bearer ' . Test::Registry::StripeConnect::_key(), 'Stripe-Version' => '2024-12-18.acacia' },
        form => \%ev,
    );
    my $dup = $tx->res->json // {};
    note 'duplicate identifier: HTTP ' . ( $tx->res->code // 'none' ) . ' error type '
        . ( $dup->{error}{type} // '(none)' ) . ' code ' . ( $dup->{error}{code} // '(none)' );
    note 'duplicate identifier message: ' . ( $dup->{error}{message} // '(none)' )
        . ' | param: ' . ( $dup->{error}{param} // '(none)' );
    my $id = $ev{identifier};
    is $tx->res->code, 400, 'a duplicate identifier is HTTP 400';
    is $dup->{error}{type}, 'invalid_request_error', 'of type invalid_request_error';
    like $dup->{error}{message}, qr/^An event already exists with identifier \Q$id\E\.$/, 'and says so';
    # The croak format the forwarder will match.
    eval { settle( $stripe->create_meter_event_async( {%ev} ) ) };
    like $@, qr/^Stripe invalid_request_error: An event already exists with identifier \Q$id\E\.(?: at |$)/,
        'create_meter_event_async croaks in the format the forwarder matches';

    my $start = $ts - $ts % 60 - 60;
    my $end   = $ts - $ts % 60 + 120;
    my $total = 0;
    my $deadline = time + 600;
    while (1) {
        my $sum = settle( $stripe->meter_event_summaries_async( $meter->{id},
            { customer => $customer->{id}, start_time => $start, end_time => $end } ) );
        $total += $_->{aggregated_value} for @{ $sum->{data} };
        last if $total || time >= $deadline;
        sleep 10;
    }
    note "summary after " . ( time - $ts ) . "s";
    # If the duplicate had counted, a late summary would read 2; give it a short extra wait.
    sleep 20 if $total == 1;
    my $final = 0;
    $final += $_->{aggregated_value} for @{ settle( $stripe->meter_event_summaries_async( $meter->{id},
        { customer => $customer->{id}, start_time => $start, end_time => $end } ) )->{data} };
    is $final, 1, 'the same identifier twice aggregates to 1';
};

END {
    return unless Test::Registry::StripeConnect::available() && $stripe;
    local $?;
    my $s = $stripe;
    eval { settle( $s->cancel_subscription_async($_) ) } for @{ $made{subscriptions} // [] };
    eval { settle( $s->delete_customer_async( $made{customer} ) ) }          if $made{customer};
    eval { settle( $s->_request_async( 'POST', "billing/meters/$made{meter}/deactivate", {}, undef, 1 ) ) } if $made{meter};
    eval { settle( $s->_request_async( 'POST', "prices/$made{price}", { active => 'false' }, undef, 1 ) ) }     if $made{price};
    eval { settle( $s->_request_async( 'POST', "products/$made{product}", { active => 'false' }, undef, 1 ) ) } if $made{product};
}

done_testing;
