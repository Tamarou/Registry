# ABOUTME: Asynchronous Stripe API service wrapper using Mojo::UserAgent
# ABOUTME: Provides modern Stripe API support with webhook verification and async operations
use 5.42.0;

use Object::Pad;

class Registry::Service::Stripe {
    use Mojo::Promise;
    use Mojo::UserAgent;
    use Mojo::JSON qw(encode_json decode_json);
    use Digest::SHA qw(hmac_sha256_hex);
    use Carp qw(croak shortmess);
    use Registry::Service::Stripe::Error;

    field $ua :reader = Mojo::UserAgent->new;
    field $api_key :param;
    field $api_version :param = '2024-12-18.acacia'; # Stripe release name for this API date; the bare date is rejected as invalid
    field $webhook_secret :param = undef;
    field $stripe_account :param :reader = undef;
    
    # Configure user agent for optimal performance
    ADJUST {
        $ua->max_redirects(3);
        $ua->connect_timeout(10);
        $ua->request_timeout(30);
    }
    
    # The guarded constructor. Every caller that builds a client from the
    # environment goes through here so the live-key rule is stated once:
    # development and test shells routinely carry an sk_live_ key, and using it
    # reaches the real Stripe API and can create real charges and real
    # connected accounts.
    sub from_env ($class) {
        my $api_key = $ENV{STRIPE_SECRET_KEY} || die "STRIPE_SECRET_KEY not set";

        if ($api_key =~ /^[sr]k_live_/ && ($ENV{MOJO_MODE} // '') ne 'production') {
            die "Refusing to use a live Stripe key (sk_live_ or rk_live_) outside production "
              . "(MOJO_MODE=" . ($ENV{MOJO_MODE} // 'unset') . "); "
              . "set a Stripe test key (sk_test_) for development and tests.\n";
        }

        return $class->new(
            api_key        => $api_key,
            webhook_secret => $ENV{STRIPE_WEBHOOK_SECRET},
        );
    }

    # A client for one connected account: every request it makes names that
    # account in a Stripe-Account header. The platform's own calls use the
    # unbound client from_env returns. The id goes into a header, so only
    # acct_ followed by word characters is accepted (no CR/LF injection), and
    # undef or '' never quietly yields a client acting on the platform account.
    method for_account($account_id) {
        croak "Stripe account id must look like acct_<alnum>"
            unless defined $account_id && $account_id =~ /\Aacct_[A-Za-z0-9_]+\z/;

        return (ref $self)->new(
            api_key        => $api_key,
            api_version    => $api_version,
            webhook_secret => $webhook_secret,
            stripe_account => $account_id,
        );
    }

    # The seconds between the tries of a request whose idempotency key is in use.
    my @IN_USE_WAITS = ( 0.25, 0.5, 1, 2, 4 );

    # Stripe refuses a request while another with the same idempotency key still
    # runs, as when a button is pressed twice at once. It did nothing for the
    # refused one, and soon answers it as it answered the first, so it is sent
    # again, on a timer that keeps nobody else waiting.
    method _request_async($method, $endpoint, $data = {}, $idempotency_key = undef, $on_platform = 0) {
        my @waits = @IN_USE_WAITS;
        my $send = sub { $self->_send_async( $method, $endpoint, $data, $idempotency_key, $on_platform ) };
        return $send->() unless defined $idempotency_key;
        my $try = sub {
            my $again = __SUB__;
            return $send->()->catch( sub ($error) {
                die $error unless @waits && $error =~ /\(idempotency_key_in_use\)/;
                return Mojo::Promise->timer( shift @waits )->then($again);
            } );
        };
        return $try->();
    }

    # $on_platform drops Stripe-Account, for objects only the platform's own
    # account holds.
    method _send_async($method, $endpoint, $data, $idempotency_key, $on_platform) {
        my $url = "https://api.stripe.com/v1/$endpoint";
        my $headers = {
            'Authorization' => "Bearer $api_key",
            'Stripe-Version' => $api_version,
            'User-Agent' => 'Registry/1.0 (https://registry.com)',
        };
        $headers->{'Idempotency-Key'} = $idempotency_key if defined $idempotency_key;
        $headers->{'Stripe-Account'} = $stripe_account if defined $stripe_account && !$on_platform;
        
        my $promise;
        
        if ($method eq 'GET') {
            # For GET requests, put data in query parameters
            my $url_with_params = Mojo::URL->new($url);
            $url_with_params->query($data) if keys %$data;
            $promise = $ua->get_p($url_with_params => $headers);
        } else {
            # For POST/PUT/DELETE, send as form data
            my $tx = $ua->build_tx($method => $url => $headers => form => $data);
            $promise = $ua->start_p($tx);
        }

        # The request holds its client's user agent until Stripe answers. A
        # client nobody else holds (one made for a single call) would otherwise
        # be freed mid-request, and Mojo::UserAgent's DESTROY closes the
        # connection: "Premature connection close".
        my $held_ua = $ua;
        return $promise->then(sub ($tx) {
            undef $held_ua;
            my $res = $tx->result;
            
            unless ($res->is_success) {
                my $error_body = $res->body // '';
                my %is = ( status => $res->code, request_id => $res->headers->header('Request-Id') );
                my $said;
                try { $said = decode_json($error_body)->{error} }
                catch ($e) {
                    die Registry::Service::Stripe::Error->new( %is, type => 'API Error',
                        text => shortmess("Stripe API Error: HTTP $is{status} - $error_body") );
                }

                my $type = $said->{type} // 'api_error';
                my $code = $said->{code} // '';
                die Registry::Service::Stripe::Error->new( %is, type => $type, code => $code, param => $said->{param},
                    text => shortmess( "Stripe $type: " . ( $said->{message} // 'Unknown Stripe error' ) . ( $code ? " ($code)" : '' ) ) );
            }
            
            return decode_json($res->body);
        });
    }
    
    # Connect Accounts API
    #
    # The platform creates the connected account and then hands the tenant a
    # single-use hosted link to finish onboarding on Stripe. Nothing else in
    # Registry could do either, which is why tenants.stripe_connect_account_id
    # was only ever written by test fixtures (#439) -- and why the readiness
    # gate on publishing a priced session could never pass for anybody.
    method create_account_async($params) {
        my %p  = %$params;
        my $ik = delete $p{_idempotency_key};
        return $self->_request_async('POST', 'accounts', \%p, $ik);
    }

    method retrieve_account_async($account_id) {
        return $self->_request_async('GET', "accounts/$account_id");
    }

    # Account links expire in minutes and are single-use, so one is minted per
    # visit rather than stored. refresh_url is where Stripe sends a caller
    # holding an expired link; it has to mint another.
    method create_account_link_async($params) {
        return $self->_request_async('POST', 'account_links', $params);
    }

    # Payment Intents API
    method create_payment_intent_async($params) {
        my %p  = %$params;  # ponytail: shallow copy avoids mutating caller's hashref
        my $ik = delete $p{_idempotency_key};
        return $self->_request_async('POST', 'payment_intents', \%p, $ik);
    }
    
    method retrieve_payment_intent_async($intent_id, $params = {}) {
        return $self->_request_async('GET', "payment_intents/$intent_id", $params);
    }
    
    method confirm_payment_intent_async($intent_id, $params = {}) {
        return $self->_request_async('POST', "payment_intents/$intent_id/confirm", $params);
    }
    
    method cancel_payment_intent_async($intent_id, $params = {}) {
        my %p  = %$params;
        my $ik = delete $p{_idempotency_key};
        return $self->_request_async('POST', "payment_intents/$intent_id/cancel", \%p, $ik);
    }
    
    # Customers API
    method create_customer_async($params) {
        my %p  = %$params;
        my $ik = delete $p{_idempotency_key};
        return $self->_request_async('POST', 'customers', \%p, $ik);
    }
    
    # Search is eventually consistent; a lookup before a create, never a lock.
    method search_customers_async($params) {
        return $self->_request_async('GET', 'customers/search', $params);
    }

    method retrieve_customer_async($customer_id) {
        return $self->_request_async('GET', "customers/$customer_id");
    }
    
    method update_customer_async($customer_id, $params) {
        return $self->_request_async('POST', "customers/$customer_id", $params);
    }
    
    method delete_customer_async($customer_id) {
        return $self->_request_async('DELETE', "customers/$customer_id");
    }
    
    # Payment Methods API
    method create_payment_method_async($params) {
        return $self->_request_async('POST', 'payment_methods', $params);
    }
    
    method retrieve_payment_method_async($pm_id) {
        return $self->_request_async('GET', "payment_methods/$pm_id");
    }
    
    method attach_payment_method_async($pm_id, $customer_id) {
        return $self->_request_async('POST', "payment_methods/$pm_id/attach", {
            customer => $customer_id
        });
    }
    
    method detach_payment_method_async($pm_id) {
        return $self->_request_async('POST', "payment_methods/$pm_id/detach");
    }
    
    method list_customer_payment_methods_async($customer_id, $type = 'card') {
        return $self->_request_async('GET', 'payment_methods', {
            customer => $customer_id,
            type => $type
        });
    }
    
    # Subscriptions API
    method create_subscription_async($params) {
        my %p  = %$params;
        my $ik = delete $p{_idempotency_key};
        return $self->_request_async('POST', 'subscriptions', \%p, $ik);
    }
    
    method list_subscriptions_async($params = {}) {
        return $self->_request_async('GET', 'subscriptions', $params);
    }

    method create_subscription_item_async($params) {
        my %p  = %$params;
        my $ik = delete $p{_idempotency_key};
        return $self->_request_async('POST', 'subscription_items', \%p, $ik);
    }

    method retrieve_subscription_async($subscription_id, $params = {}) {
        return $self->_request_async('GET', "subscriptions/$subscription_id", $params);
    }
    
    method update_subscription_async($subscription_id, $params) {
        return $self->_request_async('POST', "subscriptions/$subscription_id", $params);
    }
    
    method cancel_subscription_async($subscription_id, $params = {}) {
        my %p  = %$params;
        my $ik = delete $p{_idempotency_key};
        return $self->_request_async('DELETE', "subscriptions/$subscription_id", \%p, $ik);
    }

    # Subscription Schedules API
    #
    # An instalment plan is a fixed number of charges, not an open-ended
    # subscription: "$300 in three" ends after the third. A schedule says that
    # directly -- phases with an iteration count and end_behavior=cancel --
    # where a plain subscription would need a cancel_at computed from the
    # cadence and would still charge an equal amount every time.
    #
    # Equal amounts are the thing instalments cannot promise. $100 in three is
    # 33.33 / 33.33 / 33.34, and the odd cent has to land somewhere, so the last
    # charge differs from the others. Phases are what let it.
    method create_subscription_schedule_async($params) {
        my %p  = %$params;
        my $ik = delete $p{_idempotency_key};
        return $self->_request_async('POST', 'subscription_schedules', \%p, $ik);
    }

    method retrieve_subscription_schedule_async($schedule_id) {
        return $self->_request_async('GET', "subscription_schedules/$schedule_id");
    }

    method list_subscription_schedules_async($params = {}) {
        return $self->_request_async('GET', 'subscription_schedules', $params);
    }

    method update_subscription_schedule_async($schedule_id, $params) {
        my %p  = %$params;
        my $ik = delete $p{_idempotency_key};
        return $self->_request_async('POST', "subscription_schedules/$schedule_id", \%p, $ik);
    }

    method cancel_subscription_schedule_async($schedule_id, $params = {}) {
        my %p  = %$params;
        my $ik = delete $p{_idempotency_key};
        return $self->_request_async('POST', "subscription_schedules/$schedule_id/cancel", \%p, $ik);
    }

    # Invoices API (for subscription payment tracking)
    method list_invoices_async($params = {}) {
        return $self->_request_async('GET', 'invoices', $params);
    }

    method retrieve_invoice_async($invoice_id) {
        return $self->_request_async('GET', "invoices/$invoice_id");
    }

    # An open invoice becomes void: it can no longer be paid.
    method void_invoice_async($invoice_id, $params = {}) {
        my %p  = %$params;
        my $ik = delete $p{_idempotency_key};
        return $self->_request_async('POST', "invoices/$invoice_id/void", \%p, $ik);
    }
    
    # Refunds API
    method create_refund_async($params) {
        my %p  = %$params;  # ponytail: shallow copy avoids mutating caller's hashref
        my $ik = delete $p{_idempotency_key};
        return $self->_request_async('POST', 'refunds', \%p, $ik);
    }
    
    method retrieve_refund_async($refund_id) {
        return $self->_request_async('GET', "refunds/$refund_id");
    }

    method list_refunds_async($params) {
        return $self->_request_async('GET', 'refunds', $params);
    }

    # Charges API
    method retrieve_charge_async($charge_id) {
        croak "Stripe charge id must look like ch_<alnum or _>"
            unless defined $charge_id && $charge_id =~ /\A(?:ch|py)_[A-Za-z0-9_]+\z/;
        return $self->_request_async('GET', "charges/$charge_id");
    }

    # Application Fees API
    #
    # Returning the platform's fee is the exception to keeping it on a refund
    # (005). A fee is an object on the platform's own account, so these calls
    # never send Stripe-Account, whichever client they are made on. The id goes
    # into the URL path, so only fee_ followed by alphanumerics is accepted.
    sub _check_fee_id ($fee_id) {
        croak "Stripe application fee id must look like fee_<alnum>"
            unless defined $fee_id && $fee_id =~ /\Afee_[A-Za-z0-9]+\z/;
    }

    method create_application_fee_refund_async($fee_id, $params = {}) {
        _check_fee_id($fee_id);
        my %p  = %$params;
        my $ik = delete $p{_idempotency_key};
        return $self->_request_async('POST', "application_fees/$fee_id/refunds", \%p, $ik, 1);
    }

    method retrieve_application_fee_async($fee_id) {
        _check_fee_id($fee_id);
        return $self->_request_async('GET', "application_fees/$fee_id", {}, undef, 1);
    }
    
    # Prices API (for subscriptions)
    method create_price_async($params) {
        my %p  = %$params;
        my $ik = delete $p{_idempotency_key};
        return $self->_request_async('POST', 'prices', \%p, $ik);
    }
    
    method retrieve_price_async($price_id) {
        return $self->_request_async('GET', "prices/$price_id");
    }
    
    method list_prices_async($params = {}) {
        return $self->_request_async('GET', 'prices', $params);
    }
    
    # Products API
    method create_product_async($params) {
        my %p  = %$params;
        my $ik = delete $p{_idempotency_key};
        return $self->_request_async('POST', 'products', \%p, $ik);
    }
    
    method retrieve_product_async($product_id) {
        return $self->_request_async('GET', "products/$product_id");
    }
    
    # Billing Meters API: objects only the platform's own account holds, so
    # these are for the unbound client and never send Stripe-Account.
    method create_billing_meter_async($params) {
        my %p  = %$params;
        my $ik = delete $p{_idempotency_key};
        return $self->_request_async('POST', 'billing/meters', \%p, $ik, 1);
    }

    method list_billing_meters_async($params = {}) {
        return $self->_request_async('GET', 'billing/meters', $params, undef, 1);
    }

    method create_meter_event_async($params) {
        my %p  = %$params;
        my $ik = delete $p{_idempotency_key};
        return $self->_request_async('POST', 'billing/meter_events', \%p, $ik, 1);
    }

    method meter_event_summaries_async($meter_id, $params = {}) {
        croak "Stripe meter id must look like mtr_<alnum>"
            unless defined $meter_id && $meter_id =~ /^mtr_\w+\z/;
        return $self->_request_async('GET', "billing/meters/$meter_id/event_summaries", $params, undef, 1);
    }

    # Webhook signature verification
    method verify_webhook_signature($payload, $signature_header) {
        croak "Webhook secret not configured" unless $webhook_secret;
        
        # Parse signature header (format: t=timestamp,v1=signature)
        my %signatures;
        for my $pair (split /,/, $signature_header) {
            my ($key, $value) = split /=/, $pair, 2;
            $signatures{$key} = $value;
        }
        
        my $timestamp = $signatures{t} or croak "Invalid signature header: missing timestamp";
        my $signature = $signatures{v1} or croak "Invalid signature header: missing v1 signature";
        
        # Check timestamp (must be within 5 minutes)
        my $current_time = time;
        if (abs($current_time - $timestamp) > 300) {
            croak "Webhook timestamp too old";
        }
        
        # Compute expected signature
        my $signed_payload = "$timestamp.$payload";
        my $expected_signature = hmac_sha256_hex($signed_payload, $webhook_secret);
        
        # Constant-time comparison to prevent timing attacks
        unless ($self->_secure_compare($signature, $expected_signature)) {
            croak "Invalid webhook signature";
        }
        
        return 1;
    }
    
    # Block on a promise and return its RESOLVED value, or re-die its rejection.
    # Mojo::Promise::wait returns 1 (or undef inside a running ioloop), never
    # the resolved value, so sync wrappers must capture the settlement
    # explicitly. Dies loudly if the promise never settles (e.g. called from
    # inside a running event loop, where blocking is impossible) instead of
    # silently returning undef.
    method _await ($promise) {
        my ($settled, $resolved, $rejected);
        $promise->then(
            sub { $resolved = shift; $settled = 1 },
            sub { $rejected = shift // 'unknown promise rejection'; $settled = 1 },
        )->wait;
        die "Synchronous Stripe call did not settle - it was likely made "
          . "inside a running event loop; use the _async variant there.\n"
            unless $settled;
        die $rejected if defined $rejected;
        return $resolved;
    }

    # Synchronous wrapper methods for backward compatibility
    method create_account($params) {
        return $self->_await($self->create_account_async($params));
    }

    method retrieve_account($account_id) {
        return $self->_await($self->retrieve_account_async($account_id));
    }

    method create_account_link($params) {
        return $self->_await($self->create_account_link_async($params));
    }

    method create_subscription_schedule($params) {
        return $self->_await($self->create_subscription_schedule_async($params));
    }

    method retrieve_refund($refund_id) {
        return $self->_await($self->retrieve_refund_async($refund_id));
    }

    method retrieve_subscription_schedule($schedule_id) {
        return $self->_await($self->retrieve_subscription_schedule_async($schedule_id));
    }

    method list_subscription_schedules($params = {}) {
        return $self->_await($self->list_subscription_schedules_async($params));
    }

    # Every subscription schedule matching $params, all pages: a page starts after the last
    # schedule of the one before while Stripe says there is more. One definition of paging for
    # the three places that look a customer's schedules up.
    method list_all_subscription_schedules($params = {}) {
        my %ask = ( limit => 100, %$params );
        my @all;
        while (1) {
            my $page = $self->list_subscription_schedules( {%ask} );
            my @data = @{ $page->{data} // [] };
            push @all, @data;
            return \@all unless $page->{has_more} && @data && defined $data[-1]{id};
            $ask{starting_after} = $data[-1]{id};
        }
    }

    method list_all_subscription_schedules_async($params = {}) {
        return $self->_all_schedule_pages_async( { limit => 100, %$params }, [] );
    }

    method _all_schedule_pages_async($ask, $all) {
        return $self->list_subscription_schedules_async( {%$ask} )->then( sub ($page) {
            my @data = @{ $page->{data} // [] };
            push @$all, @data;
            return $all unless $page->{has_more} && @data && defined $data[-1]{id};
            return $self->_all_schedule_pages_async( { %$ask, starting_after => $data[-1]{id} }, $all );
        } );
    }

    method create_product($params) {
        return $self->_await($self->create_product_async($params));
    }

    method cancel_subscription_schedule($schedule_id, $params = {}) {
        return $self->_await($self->cancel_subscription_schedule_async($schedule_id, $params));
    }

    method create_payment_intent($params) {
        return $self->_await($self->create_payment_intent_async($params));
    }

    method retrieve_payment_intent($intent_id) {
        return $self->_await($self->retrieve_payment_intent_async($intent_id));
    }

    method cancel_payment_intent($intent_id) {
        return $self->_await($self->cancel_payment_intent_async($intent_id));
    }

    method create_refund($params) {
        return $self->_await($self->create_refund_async($params));
    }

    method create_application_fee_refund($fee_id, $params = {}) {
        return $self->_await($self->create_application_fee_refund_async($fee_id, $params));
    }

    method create_customer($params) {
        return $self->_await($self->create_customer_async($params));
    }

    method create_subscription($params) {
        return $self->_await($self->create_subscription_async($params));
    }

    method retrieve_subscription($subscription_id) {
        return $self->_await($self->retrieve_subscription_async($subscription_id));
    }

    method update_subscription($subscription_id, $params) {
        return $self->_await($self->update_subscription_async($subscription_id, $params));
    }

    method cancel_subscription($subscription_id, $params = {}) {
        return $self->_await($self->cancel_subscription_async($subscription_id, $params));
    }

    method retrieve_invoice($invoice_id) {
        return $self->_await($self->retrieve_invoice_async($invoice_id));
    }

    method void_invoice($invoice_id, $params = {}) {
        return $self->_await($self->void_invoice_async($invoice_id, $params));
    }

    method list_invoices($params = {}) {
        return $self->_await($self->list_invoices_async($params));
    }
    
    # Helper method for secure string comparison
    method _secure_compare($a, $b) {
        return 0 if length($a) != length($b);
        
        my $result = 0;
        for my $i (0 .. length($a) - 1) {
            $result |= ord(substr($a, $i, 1)) ^ ord(substr($b, $i, 1));
        }
        
        return $result == 0;
    }
    
    # Batch operations for efficiency
    method batch_async($operations) {
        my @promises = map {
            my $op = $_;
            $self->_request_async($op->{method}, $op->{endpoint}, $op->{data} // {});
        } @$operations;
        
        return Mojo::Promise->all(@promises);
    }
    
    # Error handling helpers
    method is_card_error($error) {
        return $error =~ /card_error:/;
    }
    
    method is_authentication_error($error) {
        return $error =~ /authentication_error:/;
    }
    
    method is_api_error($error) {
        return $error =~ /api_error:/;
    }
}

1;