# ABOUTME: Recurring Minion sweep that gives each published version's meters a Stripe Billing Meter and a $0 metered price.
# ABOUTME: Finds or creates the meter by its key, creates the price keyed by version and meter, and stores what Stripe returns.
use 5.42.0;
use Object::Pad;

class Registry::Job::MeterBillingSetup {
    use Registry::Job::Recurring;
    use Registry::DAO::OfferVersion;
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

    method run ($job) {
        my $app      = $job->app;
        my $registry = $app->dao('registry')->db;
        my %account  = map { $_->{slug} => $_->{account} } Registry::DAO::Tenant->with_connect_account($registry)->@*;
        my ( @covered, @skipped, $linked );
        $linked = 0;
        for my $slug ( map { $_->{slug} } Registry::DAO::Tenant->get_all_tenant_schemas($registry)->@* ) {
            # One broken tenant must not hold up the rest; it is reported by slug, as the other sweeps do.
            try {
                my $ok   = 1;
                my $db   = $app->dao($slug)->db;
                my $rows = Registry::DAO::OfferVersion->meters_without_stripe($db);
                if (@$rows) {
                    # The platform's own meters are the platform account's; a tenant's, its connected account's.
                    my $stripe = Registry::Service::Stripe->from_env;
                    if ( $slug ne 'registry' ) {
                        die "tenant $slug has no Stripe account\n" unless $account{$slug};
                        $stripe = $stripe->for_account( $account{$slug} );
                    }
                    my ( $n, $refused ) = $self->link_meters( $db, $stripe, $rows );
                    $linked += $n;
                    # A priced row is reported by tenant like any other failure, but never held the rest up.
                    for my $why (@$refused) {
                        $app->log->error("meter_billing_setup: tenant $slug: $why");
                        push @skipped, { slug => $slug, error => $why };
                        $ok = 0;
                    }
                }
                push @covered, $slug if $ok;
            }
            catch ($e) {
                ( my $reason = "$e" ) =~ s/\s+/ /g;
                $app->log->error("meter_billing_setup: tenant $slug failed: $reason");
                push @skipped, { slug => $slug, error => $reason };
            }
        }
        return $job->finish( { tenants_covered => \@covered, tenants_skipped => \@skipped, meters_linked => $linked } );
    }

    # Each row's meter (found, else created) and $0 price; a row is stored only once both exist,
    # so a failure leaves it for the next run. A priced row is refused, with no Stripe call, and the
    # rest go on. Returns the number linked and the refusals.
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
            my $price = $stripe->_await( $stripe->create_price_async( {
                currency                => $row->{currency},
                unit_amount             => 0,
                'recurring[interval]'   => 'month',
                'recurring[usage_type]' => 'metered',
                'recurring[meter]'      => $meter_id{$key},
                'product_data[name]'    => "Registry metered use: $key",
                _idempotency_key        => "registry-meter-price:$version:$key",
            } ) );
            Registry::DAO::OfferVersion->set_meter_stripe_ids( $db, $version, $key, $meter_id{$key}, $price->{id} );
            $linked++;
        }
        return ( $linked, \@refused );
    }

    # An active meter whose event_name is $key, else a new one.
    method meter_for ( $stripe, $key ) {
        my $listed = $stripe->_await( $stripe->list_billing_meters_async( { limit => 100 } ) );
        my ($found) = grep { ( $_->{event_name} // '' ) eq $key && ( $_->{status} // '' ) eq 'active' } @{ $listed->{data} // [] };
        return $found->{id} if $found;
        my $made = $stripe->_await( $stripe->create_billing_meter_async( {
            display_name                          => "Registry $key",
            event_name                            => $key,
            'default_aggregation[formula]'        => 'sum',
            'customer_mapping[type]'              => 'by_id',
            'customer_mapping[event_payload_key]' => 'stripe_customer_id',
            'value_settings[event_payload_key]'   => 'value',
            _idempotency_key                      => "registry-meter:$key",
        } ) );
        return $made->{id};
    }
}
