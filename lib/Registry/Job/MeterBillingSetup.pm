# ABOUTME: Recurring Minion sweep that gives each published version's meters a Stripe Billing Meter and a $0 metered price, and each holder its Customer and $0 subscription.
# ABOUTME: Stripe is the source of truth: each object is found by its key or metadata before it is created, and what Stripe holds is stored.
use 5.42.0;
use Object::Pad;

class Registry::Job::MeterBillingSetup {
    use Registry::Job::Recurring;
    use Registry::DAO::OfferVersion;
    use Registry::DAO::Entitlement;
    use Registry::DAO::Tenant;
    use Registry::Service::Stripe;

    my $registered;

    sub register ($class, $app) {
        $registered = $app->minion;
        Registry::Job::Recurring->add_task( $app, meter_billing_setup => sub ($job, @args) {
            $class->new->run($job);
        } );
    }

    # The Minion the job was registered with; dies before any app has.
    sub minion ($class) { $registered // die "meter_billing_setup is not registered with any app\n" }

    # Per tenant schema, each unit of work on its own: an ended entitlement's subscription is cancelled,
    # meters and $0 prices are made, Customers are made, then subscriptions, then items moved to a new owner. A unit that fails is
    # reported by tenant and step and never holds up the others; what it left undone is found again.
    method run ($job) {
        my $app      = $job->app;
        my $registry = $app->dao('registry')->db;
        my %account  = map { $_->{slug} => $_->{account} } Registry::DAO::Tenant->with_connect_account($registry)->@*;
        my ( @covered, @skipped, $linked );
        $linked = 0;
        for my $slug ( map { $_->{slug} } Registry::DAO::Tenant->get_all_tenant_schemas($registry)->@* ) {
            my ( $ok, $db, $stripe ) = (1);
            # The platform's own meters and subscriptions are the platform account's; a tenant's, its connected account's.
            my $client = sub {
                return $stripe //= do {
                    my $c = Registry::Service::Stripe->from_env;
                    if ( $slug ne 'registry' ) {
                        die "tenant $slug has no Stripe account\n" unless $account{$slug};
                        $c = $c->for_account( $account{$slug} );
                    }
                    $c;
                };
            };
            my $unit = sub ( $step, $code ) {
                try { $code->() }
                catch ($e) { $ok = 0; $self->_report( $app, \@skipped, $slug, $step, "$e" ) }
            };
            $unit->( connect => sub { $db = $app->dao($slug)->db } );
            if ($db) {
                $unit->( 'ended subscriptions', sub { $self->cancel_ended( $db, $client ) } );
                $unit->( meters => sub {
                    my $rows = Registry::DAO::OfferVersion->meters_without_stripe($db);
                    return unless @$rows;
                    my ( $n, $refused ) = $self->link_meters( $db, $client->(), $rows );
                    $linked += $n;
                    # A priced row is reported like any failure, but held the rest up not at all.
                    $ok = 0, $self->_report( $app, \@skipped, $slug, meters => $_ ) for @$refused;
                } );
                # Customers are registry's: the platform's, for the tenants that hold its offers.
                $unit->( customers => sub { $self->make_customers( $db, $client ) } ) if $slug eq 'registry';
                $unit->( subscriptions => sub { $self->make_subscriptions( $db, $client ) } );
                $unit->( 'subscription items' => sub { $self->add_moved_items( $db, $client ) } );
            }
            push @covered, $slug if $ok;
        }
        return $job->finish( { tenants_covered => \@covered, tenants_skipped => \@skipped, meters_linked => $linked } );
    }

    method _report ( $app, $skipped, $slug, $step, $error ) {
        ( my $reason = $error ) =~ s/\s+/ /g;
        $app->log->error("meter_billing_setup: tenant $slug, $step: $reason");
        push @$skipped, { slug => $slug, step => $step, error => $reason };
    }

    # Runs $code on each of $rows, every one even when another failed; dies with all the failures.
    method _each ( $rows, $code ) {
        my @failed;
        for my $row (@$rows) {
            try { $code->($row) } catch ($e) { push @failed, "$e" =~ s/\s+\z//r }
        }
        die join( '; ', @failed ) . "\n" if @failed;
    }

    # Cancels each ended entitlement's subscription (an ended entitlement has no use to meter),
    # stamping the end Stripe reports.
    method cancel_ended ( $db, $client ) {
        my $ended = Registry::DAO::Entitlement->ended_with_meter_subscription($db);
        $self->_each( $ended, sub ($row) {
            my ( $id, $sub ) = $row->@{qw( entitlement_id stripe_subscription_id )};
            my $stripe   = $client->();
            my $canceled = $stripe->_await( $stripe->cancel_subscription_async( $sub,
                { _idempotency_key => "registry-meter-subscription-cancel:$sub" } ) );
            Registry::DAO::Entitlement->mark_meter_subscription_ended( $db, $id, $canceled->{canceled_at} );
        } );
    }

    # The Customer Stripe holds for the tenant (by metadata), else a new one. The idempotency key covers a
    # retry within 24 hours; the lookup covers the retry after, when a lost write-back would otherwise
    # make a duplicate. Search lags a little, so the two together. Two matches are refused, never chosen between.
    method make_customers ( $db, $client ) {
        my $tenants = Registry::DAO::Tenant->needing_meter_customer($db);
        $self->_each( $tenants, sub ($tenant) {
            my $stripe = $client->();
            my $found  = $stripe->_await( $stripe->search_customers_async( {
                query => "metadata['tenant_id']:'" . $tenant->id . "'", limit => 100 } ) )->{data} // [];
            die 'tenant ' . $tenant->slug . ' has ' . @$found . ' Stripe customers with metadata tenant_id ' . $tenant->id . ': '
                . join( ', ', map { $_->{id} } @$found ) . "\n" if @$found > 1;
            return $tenant->set_stripe_customer_id( $db, $found->[0]{id} ) if @$found;
            my $customer = $stripe->_await( $stripe->create_customer_async( {
                name                  => $tenant->name,
                'metadata[tenant_id]' => $tenant->id,
                'metadata[slug]'      => $tenant->slug,
                _idempotency_key      => 'registry-meter-customer:' . $tenant->id,
            } ) );
            $tenant->set_stripe_customer_id( $db, $customer->{id} );
        } );
    }

    # The subscriptions Stripe holds on the customer for this entitlement, canceled and expired ones left out.
    method subscriptions_for ( $stripe, $customer, $id ) {
        my ( @found, $after );
        while (1) {
            my $listed = $stripe->_await( $stripe->list_subscriptions_async( {
                customer => $customer, status => 'all', limit => 100, ( $after ? ( starting_after => $after ) : () ) } ) );
            my @page = @{ $listed->{data} // [] };
            push @found, grep { ( $_->{metadata}{entitlement_id} // '' ) eq $id && ( $_->{status} // '' ) !~ /^(?:canceled|incomplete_expired)$/ } @page;
            last if !$listed->{has_more} || !@page;
            $after = $page[-1]{id};
        }
        return @found;
    }

    # One $0 subscription per entitlement, an item for each metered price it owns: a holder has one item
    # per meter key, on its oldest in-effect entitlement with it (Stripe totals a meter per customer), and
    # Stripe refuses a subscription with no items, so an entitlement that owns none gets none.
    # No payment method: at $0 Stripe makes it active without one. As for customers, the one Stripe
    # already holds for the entitlement (metadata, not canceled or expired) is stored instead of a new one;
    # two are refused.
    method make_subscriptions ( $db, $client ) {
        my $due = Registry::DAO::Entitlement->needing_meter_subscription($db);
        $self->_each( $due, sub ($row) {
            my $id     = $row->{entitlement_id};
            my $stripe = $client->();
            my @found  = $self->subscriptions_for( $stripe, $row->{stripe_customer_id}, $id );
            die "entitlement $id has " . @found . " Stripe subscriptions on customer $row->{stripe_customer_id}: "
                . join( ', ', map { $_->{id} } @found ) . "\n" if @found > 1;
            return Registry::DAO::Entitlement->set_meter_subscription( $db, $id, $found[0]{id} ) if @found;
            my @prices = $self->uncarried( $db, $stripe, $id, $row->{price_ids} );
            return unless @prices;    # every meter is carried by a sibling: Stripe refuses a subscription with no items
            my $i   = 0;
            my $sub = $stripe->_await( $stripe->create_subscription_async( {
                customer                   => $row->{stripe_customer_id},
                ( map { ( 'items[' . $i++ . '][price]' => $_ ) } @prices ),
                'metadata[entitlement_id]' => $id,
                # An ended subscription's replacement has a key of its own: Stripe keeps a key 24 hours and would replay the cancelled one.
                _idempotency_key           => "registry-meter-subscription:$id" . ( $row->{replaces} ? ":$row->{replaces}" : '' ),
            } ) );
            Registry::DAO::Entitlement->set_meter_subscription( $db, $id, $sub->{id} );
        } );
    }

    # Of $prices, those whose meter key no other live subscription of the holder carries, as Stripe shows it.
    # Ownership goes by age, but an older entitlement can come back into effect while a newer one holds the
    # item; this keeps a meter off two live subscriptions whatever the order.
    method uncarried ( $db, $stripe, $id, $prices ) {
        my @others = Registry::DAO::Entitlement->other_live_meter_subscriptions( $db, $id )->@*;
        return @$prices unless @others;
        my %carried = map { ( $_->{price}{id} // '' ) => 1 }
            map { @{ $stripe->_await( $stripe->retrieve_subscription_async($_) )->{items}{data} // [] } } @others;
        my $key     = Registry::DAO::Entitlement->meter_keys_by_price( $db, [ $prices->@*, keys %carried ] );
        my %taken   = map { ( $key->{$_} => 1 ) } grep { $key->{$_} } keys %carried;
        return grep { !$taken{ $key->{$_} // '' } } @$prices;
    }

    # When the oldest entitlement with a meter ends, the next-oldest becomes its owner (one item per meter
    # per holder). If that one already has a subscription, the item is added to it, unless Stripe shows the
    # subscription already carries the price. Stripe is read, not our memory of it.
    # shortcut: a candidate costs 1 + N Stripe reads every sweep (its own subscription, and one for each of the
    # holder's N other live subscriptions), and stays a candidate for as long as any sibling is out of effect,
    # even when every meter it could gain is carried elsewhere. Store the items held if that costs.
    method add_moved_items ( $db, $client ) {
        my $rows = Registry::DAO::Entitlement->meter_items_possibly_missing($db);
        $self->_each( $rows, sub ($row) {
            my ( $id, $sub ) = $row->@{qw( entitlement_id stripe_subscription_id )};
            my $stripe = $client->();
            my $held   = $stripe->_await( $stripe->retrieve_subscription_async($sub) );
            my %has    = map { ( $_->{price}{id} // '' ) => 1 } @{ $held->{items}{data} // [] };
            for my $price ( grep { !$has{$_} } $self->uncarried( $db, $stripe, $id, $row->{price_ids} ) ) {
                $stripe->_await( $stripe->create_subscription_item_async( {
                    subscription => $sub, price => $price, _idempotency_key => "registry-meter-item:$sub:$price" } ) );
            }
        } );
    }

    # Each row's meter (found, else created) and $0 price (found, else created, by lookup key); a row is
    # stored only once both exist, so a failure leaves it for the next run. A priced row is refused, with
    # no Stripe call, and the rest go on. Returns the number linked and the refusals. No idempotency key is
    # sent for a meter or price: a fixed one collides across API keys on a shared Stripe account.
    method link_meters ( $db, $stripe, $rows ) {
        my ( %meter_id, $linked, @refused );
        $linked = 0;
        for my $row (@$rows) {
            my ( $version, $key ) = $row->@{qw( offer_version_id meter_key )};
            if ( $row->{unit_price_cents} != 0 ) {
                push @refused, "meter $key of version $version is priced at $row->{unit_price_cents}: metered prices are \$0";
                next;
            }
            $meter_id{$key} //= $self->meter_for( $stripe, $key );
            my ( $price, $refusal ) = $self->price_for( $stripe, $row, $meter_id{$key} );
            if ($refusal) { push @refused, $refusal; next }
            Registry::DAO::OfferVersion->set_meter_stripe_ids( $db, $version, $key, $meter_id{$key}, $price->{id} );
            $linked++;
        }
        return ( $linked, \@refused );
    }

    # The active price with lookup key registry-meter:$version:$key, else a new one. A found price is used
    # only if it is $0 on this meter, else it returns (undef, a refusal). If the create fails, the key may have been taken meanwhile: look once more.
    method price_for ( $stripe, $row, $meter ) {
        my ( $version, $key ) = $row->@{qw( offer_version_id meter_key )};
        my $lookup = "registry-meter:$version:$key";
        my $find   = sub {
            my $listed = $stripe->_await( $stripe->list_prices_async( { 'lookup_keys[]' => $lookup, active => 'true', limit => 1 } ) );
            return ( $listed->{data} // [] )->[0];
        };
        my $check = sub ($price) {
            return $price if ( $price->{unit_amount} // -1 ) == 0 && defined $meter && ( $price->{recurring}{meter} // '' ) eq $meter;
            return ( undef, "price $price->{id} with lookup key $lookup is not a \$0 price on meter $meter" );
        };
        if ( my $found = $find->() ) { return $check->($found) }
        my $made;
        try {
            $made = $stripe->_await( $stripe->create_price_async( {
                currency                => $row->{currency},
                unit_amount             => 0,
                'recurring[interval]'   => 'month',
                'recurring[usage_type]' => 'metered',
                'recurring[meter]'      => $meter,
                'product_data[name]'    => "Registry metered use: $key",
                lookup_key              => $lookup,
                # An archived price keeps its key; take it over rather than stall on it.
                transfer_lookup_key     => 'true',
            } ) );
        }
        catch ($e) {
            my $raced;
            try { $raced = $find->() } catch ($again) { die "$e; and listing again failed: $again" }
            die $e unless $raced;
            return $check->($raced);
        }
        return $made;
    }

    # An active meter whose event_name is $key, else a new one (no idempotency key: see link_meters).
    method meter_for ( $stripe, $key ) {
        my ( $found, $after );
        while (1) {
            my $listed = $stripe->_await( $stripe->list_billing_meters_async( { limit => 100, status => 'active', ( $after ? ( starting_after => $after ) : () ) } ) );
            my @page = @{ $listed->{data} // [] };
            ($found) = grep { ( $_->{event_name} // '' ) eq $key && ( $_->{status} // '' ) eq 'active' } @page;
            last if $found || !$listed->{has_more} || !@page;
            $after = $page[-1]{id};
        }
        return $found->{id} if $found;
        my $made = $stripe->_await( $stripe->create_billing_meter_async( {
            display_name                          => "Registry $key",
            event_name                            => $key,
            'default_aggregation[formula]'        => 'sum',
            'customer_mapping[type]'              => 'by_id',
            'customer_mapping[event_payload_key]' => 'stripe_customer_id',
            'value_settings[event_payload_key]'   => 'value',
        } ) );
        return $made->{id};
    }
}
