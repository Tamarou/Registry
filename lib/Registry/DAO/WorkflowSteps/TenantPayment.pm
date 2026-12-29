# ABOUTME: Signup's commit step: the tenant accepts its chosen platform offer, with no card and no subscription.
# ABOUTME: Provisions the tenant via Tenant->provision when the review page's button is pressed.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::TenantPayment :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'agreement';
    use Registry::DAO::User;
    use Registry::DAO::Tenant;
    use Registry::DAO::MeteringEvent;
    use Registry::Job::MeterBillingSetup ();
    use Registry::DAO::WaitlistEntry;
    use Registry::DAO::WorkflowSteps::SignupPlace;
    use Registry::DAO::PlatformSetting;
    use Registry::DAO::Workflow;
    use Registry::DAO;
    use Registry::Utility::ErrorHandler;
    use DateTime;
    use Registry::Utility::PriceFormat qw(format_price);
    use Registry::PriceOps::PlatformTerms qw(platform_offers_to_tenants $SOLO_OFFER_ID);
    use Registry::Utility::BaseDomain ();

    use constant PLACE_TAKEN =>
        q{Today's places for new tenants have just been taken. Leave your details on the first page and we'll email you when one opens.};

    use constant SIGNUP_UNAVAILABLE =>
        'Signup is unavailable right now: the platform has no plan on offer. Please try again later.';

    # The earlier steps the review page's Edit links open again, until this run has made its tenant.
    method revises ($run) { return $run->data->{tenant} ? () : qw( profile users ) }

    method process($db, $form_data, $run = undef) {
        Registry::DAO::WorkflowSteps::SignupPlace->refuse_off_platform($db);
        $run //= do { my $w = $self->workflow($db); $w->latest_run($db) };
        my $error_handler = Registry::Utility::ErrorHandler->new();

        # A second press of the commit button: this run already made its tenant.
        if ( my $done = $self->_provisioned( $db, $run ) ) {
            return { next_step => 'complete', tenant_created => 1, %$done };
        }

        # Asked here, before anything is written, so that no caller of this step can pass it by. Only the
        # form with the button agrees: the run may hold a word that was sent to an earlier page.
        return { next_step => $self->id, errors => ['Terms of Service must be accepted to continue'] }
            unless _text( $form_data->{terms_accepted} ) eq '1';
        if ( my $why = $self->_missing( $run->data ) ) {
            return { next_step => $self->id, errors => [$why] };
        }

        # The choice, refused before any user is written. The review page
        # posts it; a post without one re-checks the one carried. Only listed
        # offers are accepted, and none is listed with a monthly base.
        my $offers = platform_offers_to_tenants($db);
        return { next_step => $self->id, errors => [SIGNUP_UNAVAILABLE] } unless @$offers;
        my $posted = exists $form_data->{offer_version}
            ? $form_data->{offer_version}
            : $run->data->{selected_offer_version};
        my ($chosen) = grep { $_->{id} eq ( $posted // '' ) } @$offers;
        return { next_step => $self->id, errors => ['Please choose one of the plans listed.'] }
            unless $chosen;
        $run->update_data( $db, { selected_offer_version => $chosen->{id} } );

        # That write waits on a first press holding the run's lock, and returns
        # the run as it then stands: already provisioned, so show the finish
        # rather than refuse its own subdomain or count it against the limit.
        if ( my $done = $self->_provisioned( $db, $run ) ) {
            return { next_step => 'complete', tenant_created => 1, %$done };
        }

        # Check for rate limiting
        if (my $rate_limit_error = $self->check_rate_limits($db, $run)) {
            $error_handler->log_error($rate_limit_error, {
                workflow_id => $self->workflow($db)->id,
                run_id => $run->id,
                form_data => $form_data 
            });
            return {
                next_step => $self->id,
                errors => [$rate_limit_error->{user_message}],
                data => $self->prepare_payment_data($db, $run)
            };
        }
        
        # Absent Stripe keys in production is a misconfiguration -- a
        # half-finished key rotation, say -- not a green light. A
        # tenant provisioned while the platform cannot reach Stripe is one that
        # can never take a payment, and therefore one we can never earn a
        # revenue share from. Fail closed.
        if (   ( $ENV{MOJO_MODE} // '' ) eq 'production'
            && !$ENV{STRIPE_PUBLISHABLE_KEY}
            && !$ENV{STRIPE_SECRET_KEY} )
        {
            return {
                next_step => $self->id,
                errors    => ['Signup is temporarily unavailable. Please try again shortly.'],
            };
        }

        # How many studios one address may create in a day.
        #
        # The card used to bound this: #362 made provisioning require a verified
        # SetupIntent, and signup is anonymous by necessity -- you cannot require
        # a login to create an account. With the card gone (#365) the cost is
        # unbounded, and the cost is real: every provisioning clones every table
        # in the schema and claims a subdomain.
        #
        # Identity is deliberately NOT what is being checked. There is no
        # password login, so a tenant whose admin address is not controlled by
        # the person who typed it is inert -- nobody can sign in, nothing can be
        # published, nothing is served. perigrin settled that in #289: an email
        # round-trip is satisfied by a throwaway address anyway, and the
        # verification that matters is Stripe's before any money moves.
        my $refused = $self->_provisioning_rate_limited( $db, $run );

        # An address the applicant asked for and cannot have. Refused here, at
        # the commit, so they are told which word is the problem -- rather than
        # discovering a silent _1 suffix on the confirmation page, or hitting
        # tenants_slug_key as a 500 (#443).
        $refused ||= $self->_subdomain_unavailable( $db, $run );
        if ($refused) {
            # What took the place or the address may be this run's own first press. The empty merge reads the run again.
            $run->update_data( $db, {} );
            my $done = $self->_provisioned( $db, $run );
            return $done ? { next_step => 'complete', tenant_created => 1, %$done } : { next_step => $self->id, errors => [$refused] };
        }

        # Nothing to collect and nothing to charge: every listed offer has no
        # monthly base -- the platform is paid out of the revenue share on each
        # customer payment -- so the button on the review page is the commit.
        # A card form would only ever total $0.00.
        return $self->_provision_tenant( $db, $run );
    }

    method prepare_payment_data($db, $run) {
        # Get tenant subscription pricing configuration
        my $subscription_config = $self->get_subscription_config($db, $run);
        
        # Get organization info from workflow data
        my $org_data = ref $run->data->{profile} eq 'HASH' ? $run->data->{profile} : {};
        my $billing_summary = {
            organization_name => $org_data->{organization_name} || $run->data->{name} || 'Your Organization',
            subdomain => $org_data->{subdomain} || 'your-org',
            billing_email => $org_data->{billing_email} || $run->data->{billing_email},
            plan_details => $subscription_config
        };

        return {
            billing_summary     => $billing_summary,
            subscription_config => $subscription_config,
        };
    }

    # The offer version the run carries, re-read so a superseded or withdrawn
    # one is never quoted or charged; until one is carried, Solo's current
    # version, which the review page preselects, or the first listed when Solo
    # is not on offer. Undef when nothing
    # is on offer: absence is not zero, so no rate is invented.
    # The run is passed in, never looked up: latest_run is scoped to the
    # workflow alone and would price this signup from someone else's run.
    method chosen_offer ( $db, $run ) {
        my $offers  = platform_offers_to_tenants($db);
        my $carried = ( $run && $run->data || {} )->{selected_offer_version} // '';
        my ($chosen) = grep { $_->{id} eq $carried } @$offers;
        ($chosen) = grep { $_->{offer_id} eq $SOLO_OFFER_ID } @$offers unless $chosen;
        return $chosen // $offers->[0];
    }

    # The quoted and charged terms of the chosen offer version, all from the
    # version's own data; {} when nothing is on offer.
    method get_subscription_config ( $db, $run ) {
        my $offer = $self->chosen_offer( $db, $run ) or return {};
        return $self->_offer_config($offer);
    }

    method _offer_config ($offer) {
        my $amount  = $offer->{amount_cents};
        my $percent = $offer->{fraction} * 100;
        return {
            offer_version_id      => $offer->{id},
            plan_name             => $offer->{name},
            monthly_amount        => $amount,
            currency              => lc $offer->{currency},
            revenue_share_percent => $percent,
            description           => format_price( $amount, $offer->{currency} )
                . " a month, $percent% of each payment you take",
            features              => $self->_baseline_features,
            formatted_price       => $amount
                ? format_price( $amount, $offer->{currency}, suffix => '/month' )
                : 'Free',
        };
    }

    # The name of the tenant that a signup with this data makes.
    method _name ($data) { return _text( $data->{name} ) || _text( $data->{organization_name} ) }

    # Its web address. One the applicant typed is their choosing, and wins over one derived from the name. It is
    # normalised rather than taken verbatim, because the box accepts "Clay Studio" and a slug is a schema name (#443).
    # The review page shows these two, and they are what is made.
    method _address ( $db, $data ) { return Registry::DAO::Tenant->slug_for_signup( $db, $self->_address_typed($data), $self->_name($data) ) }
    method _address_typed ($data) { return ( grep { length } map { _text( $data->{$_} ) } qw( subdomain slug ) )[0] // '' }

    # Why the applicant cannot have the address that would be used, or undef. A derived one is
    # suffixed to something free, so only its shape can be wrong.
    method _subdomain_unavailable ( $db, $run ) {
        my $why = Registry::DAO::Tenant->slug_refused( $db, $self->_address( $db, $run->data || {} ) ) // return undef;
        return "$why Please choose another web address.";
    }

    use constant SIGNUPS_PER_IP_PER_DAY_DEFAULT => 1;

    # A platform_settings number, or its default when unset. Junk warns and
    # falls back to the default rather than to 0: a value nobody can parse must
    # not close signup. 0 itself is a real value -- no signups -- and not "unset".
    method _signup_limit ( $db, $key, $default ) {
        my $raw = Registry::DAO::PlatformSetting->get( $db, $key );
        return $default unless defined $raw && $raw =~ /\S/;

        my $v = trim($raw);
        return $v + 0 if $v =~ /\A[0-9]+\z/;

        warn "TenantPayment: $key is '$raw', which is not a number of tenants; using $default\n";
        return $default;
    }

    # Returns a message when this signup's address has already created
    # signups_per_ip_per_day studios in the last rolling 24 hours, or undef.
    #
    # Counted from registry.tenants itself rather than from a separate attempts
    # table, so the thing being bounded is exactly the thing recorded and the two
    # cannot drift. Registry::Middleware::RateLimit cannot serve here: its
    # counters live in one process's memory, reset on restart, are not shared
    # between instances, and are keyed per-address across all paths at 100/min --
    # which is 100 schema clones a minute.
    #
    # Inside a transaction this first takes a transaction-scoped advisory lock
    # on the address, so two signups from one address racing for its one place
    # line up: the second counts only once the first has committed its tenant.
    method _provisioning_rate_limited ( $db, $run ) {
        # Production only. There is no adversary in a test or on a developer's
        # machine, and both legitimately provision in bursts -- the Playwright
        # suite shares one database across its whole run. Gating here rather
        # than raising the number high enough to hide the control is the
        # honest shape, and t/security/provisioning-rate-limit.t sets
        # MOJO_MODE=production so the guard is still exercised rather than
        # merely present.
        return undef unless ( $ENV{MOJO_MODE} // '' ) eq 'production';

        my $ip = ( $run->data || {} )->{__remote_address} or return undef;

        $db->query( q{SELECT pg_advisory_xact_lock(hashtext(?))}, "registry.signup-limit:$ip" )
            unless $db->dbh->{AutoCommit};

        my $limit = $self->_signup_limit( $db, 'signups_per_ip_per_day', SIGNUPS_PER_IP_PER_DAY_DEFAULT );

        my $n = $db->query( q{
            SELECT count(*) AS n
              FROM registry.tenants
             WHERE created_from_ip = ?
               AND created_at > now() - interval '24 hours'
        }, $ip )->hash->{n};

        return 'A tenant has already been created from this connection today. '
             . 'Please try again tomorrow, or contact support if you need more than one set up.'
            if $n >= $limit;

        return undef;
    }

    # What every tier includes. Lives here rather than in the plan row because
    # it is the same list for all of them -- a plan that genuinely offers more
    # says so in its own pricing_configuration->>'features' and overrides this.
    method _baseline_features {
        return [
            'Unlimited student enrollments',
            'Attendance tracking and reporting',
            'Parent communication tools',
            'Payment processing',
            'Waitlist management',
            'Teachers assigned to programs and classes',
            'Enrollment, attendance and waitlist lists to download'
        ];
    }

    # What was typed, without the spaces around it; nothing for what is no text.
    sub _text ($value) { return defined $value && !ref $value ? trim($value) : '' }

    # Says what a signup must have and the run's data lacks, or undef.
    method _missing ($data) {
        my $has = sub (@names) { return grep { _text( $data->{$_} ) } @names };
        my @missing;
        push @missing, 'Organization name' unless $has->(qw( name organization_name ));
        push @missing, 'Contact email'     unless $has->(qw( billing_email admin_email ));
        push @missing, 'Admin name'        unless $has->('admin_name');
        push @missing, 'Admin email'       unless $has->('admin_email');
        return @missing ? 'Missing required information: ' . join( ', ', @missing ) : undef;
    }

    # The people a signup names, the administrator first, as { name, email, username, role, invite_pending },
    # and what is wrong with them. It looks nobody up, so what it says is about what was typed.
    # The names are in the admin_* fields and team_members.
    method _people ($data) {
        my $team  = $data->{team_members};
        my @typed = ( { map { $_ => $data->{"admin_$_"} } qw( name email username ) },
            grep { ref eq 'HASH' && length( _text( $_->{name} ) . _text( $_->{email} ) ) } ref $team eq 'ARRAY' ? @$team : () );

        my ( @people, @wrong );
        for my $typed (@typed) {
            my $is_admin = !@people;
            my %person   = map { $_ => _text( $typed->{$_} ) } qw( name email username );
            my $who      = $is_admin ? 'the administrator' : length $person{name} ? substr( $person{name}, 0, 50 ) : substr( $person{email}, 0, 50 );
            $person{role} = $is_admin ? 'admin' : _text( $typed->{user_type} ) || 'staff';
            $person{invite_pending} = $is_admin ? 0 : 1;
            push @wrong, "Give a name for $who."           unless length $person{name};
            push @wrong, "Give an email address for $who." unless length $person{email};
            push @wrong, "Choose Staff or Administrator as the role of $who." unless $person{role} =~ /\A(?:staff|admin)\z/;
            push @wrong, map {"The $_ of $who is too long: 255 characters at most."} grep { length $person{$_} > 255 } qw( name email username );
            $person{username} = Registry::DAO::User->username_wanted( $person{email} ) unless length $person{username};
            push @people, \%person;
        }
        return ( \@people, \@wrong );
    }

    # The two steps before this one ask who the people are, and for the name and the address. Whether an
    # address is free is asked when the tenant is made: until then somebody else may take it or give it up.
    method refuse_answers ( $slug, $data ) {
        return ( $self->_people($data) )[1]->@* if $slug eq 'users';
        return if $slug ne 'profile';
        my $typed = $self->_address_typed($data);
        my $why   = Registry::DAO::Tenant->slug_misshapen( Registry::DAO::Tenant->slug_for_name( length $typed ? $typed : $self->_name($data) ) );
        return $why ? "$why You can type another one below." : ();
    }

    # _provision_tenant: builds the user list from run data, calls Tenant->provision,
    # which accepts the run's chosen platform offer for the new tenant, marks
    # team members invite_pending for the admin to invite later, stores tenant
    # info in run data, and returns the step result: complete, with
    # tenant/organization_name/subdomain/admin_email keys, or the review page
    # again re-quoting the offer when the choice is no longer on offer. Users,
    # tenant, schema and entitlement are written in one transaction.
    method _provision_tenant($db, $run) {
        if ( my $done = $self->_provisioned( $db, $run ) ) {
            return { next_step => 'complete', tenant_created => 1, %$done };
        }
        my $data = $run->data;

        # Re-read before any write: only a platform offer to tenants, never its
        # offer to itself or another tenant's; the accept re-checks it is
        # still current under a lock. Its plan is the version's, never the form's.
        my ($offer) = grep { $_->{id} eq ( $data->{selected_offer_version} // '' ) }
            platform_offers_to_tenants($db)->@*;
        return $self->_requote( $db, $run ) unless $offer;
        my $tx = $db->begin;

        # Two presses of the button can both pass the early check above. The
        # empty merge takes the run's row lock and re-reads its data, so the
        # second press waits here and finds the tenant the first one made.
        $run->update_data( $db, {} );
        if ( my $done = $self->_provisioned( $db, $run ) ) {
            return { next_step => 'complete', tenant_created => 1, %$done };
        }
        $data = $run->data;

        # The authoritative check, under the lock, so the count and the insert
        # below serialize. The one in process() is only the cheap early refusal.
        if ( my $error = $self->_provisioning_rate_limited( $db, $run ) ) {
            return { next_step => $self->id, errors => [$error] };
        }

        # So is this one: a page behind the review may have been emptied since.
        if ( my $why = $self->_missing($data) ) {
            return { next_step => $self->id, errors => [$why] };
        }

        # The day's places, under their lock to commit: a place held for this run
        # is used up with the studio; with none, the signup needs a free place
        # that nobody waiting is owed. The first page only looked.
        my $place_resource = Registry::DAO::WorkflowSteps::SignupPlace->signup_resource($db);
        my $held;
        if ($place_resource) {
            Registry::DAO::MeteringEvent->lock_for( $db, $place_resource->id );
            $held = Registry::DAO::WaitlistEntry->held_signup_place( $db, $data->{waitlist_entry_id} );
            return { next_step => $self->id, errors => [PLACE_TAKEN] }
                if $data->{waitlist_entry_id} ? !$held : Registry::DAO::WorkflowSteps::SignupPlace->is_full( $db, $place_resource );
        }

        my ( $people, $wrong ) = $self->_people($data);
        return { next_step => $self->id, errors => $wrong } if @$wrong;

        # Signups take turns from here, as they do in provision: one that names the
        # same address, or gets the same username, finds what the one before made.
        $db->query('LOCK TABLE registry.tenants IN SHARE ROW EXCLUSIVE MODE');

        # Checked again: the address may have been edited since process() did, or taken by the signup before.
        if ( my $why = $self->_subdomain_unavailable( $db, $run ) ) {
            return { next_step => $self->id, errors => [$why] };
        }

        # Whoever has the address is meant, whatever username was typed beside it.
        # Anyone else gets a new account. A username that is taken gets a number, so
        # the answer is the same for both. Someone named twice, as the admin and in
        # the team, is one person, as named first.
        my ( @user_objects, %told );
        for my $person (@$people) {
            my ($user) = Registry::DAO::User->find( $db, { email => $person->{email} } );
            $user //= Registry::DAO::User->create( $db, {
                $person->%{qw( name email invite_pending )},
                username       => Registry::DAO::User->free_username( $db, $person->{username} ),
                user_type      => $person->{role},
                beside_similar => 1,
            } );
            next if $told{ $user->id };
            push @user_objects, $user;
            $told{ $user->id } = $person;
        }

        my $org_name       = $self->_name($data);
        my %provision_data = (
            name  => $org_name,
            slug  => $self->_address( $db, $data ),
            users => \@user_objects,
            people => \%told,
        );

        # Server-derived, from WorkflowRunner->server_owned -- see the rate limit
        # above, and the note there about why a client-supplied address would be
        # a limit the client sets for itself.
        $provision_data{created_from_ip} = $data->{__remote_address}
            if $data->{__remote_address};

        # The new tenant accepts its chosen offer from the moment it exists.
        $provision_data{platform_entitlement} =
            { offer_version_id => $offer->{id}, payment_plan_id => $offer->{plan_id} };

        my $tenant;
        try { $tenant = Registry::DAO::Tenant->provision( $db, \%provision_data ) }
        catch ($e) {
            die $e unless $e isa Registry::DAO::Entitlement::Refused;
            undef $tx;    # rolls back the users and tenant
            return $self->_requote( $db, $run );
        }

        # The signup is registry's use of its own `new studio signup`, recorded
        # in the transaction that inserts the tenant so a rollback records
        # nothing. Only the tenant id is kept: the address stays on the tenant.
        # The holder is registry because Tenant->provision resets search_path.
        Registry::DAO::MeteringEvent->record( $db, {
            meter_key => 'tenant_signups', resource => 'new studio signup',
            source_kind => 'tenant', source_id => $tenant->id,
        } );
        $held->accept_signup( $db, $tenant->id ) if $held;

        # Deliberately NOT sending the invitations here.
        #
        # Signup is anonymous, the team-member addresses are whatever the caller
        # typed on the form, and delivery is real now.
        # Mailing them made an unauthenticated form into an outbound mailer for
        # attacker-chosen recipients, carrying our sending domain and a working
        # magic link into a tenant the recipient never asked to join (#438).
        # #289 said this became real "the day that TODO is implemented". It did.
        #
        # The people are still created, marked invite_pending, and the admin
        # sends their invitations from the people page once signed in -- which is
        # itself proof they hold the address the tenant was created with. Nothing
        # leaves the building on an anonymous request.

        my $admin_email = $people->[0]{email};
        my $result = {
            tenant            => $tenant->id,
            organization_name => $org_name,
            subdomain         => $tenant->slug,
            admin_email       => $admin_email,
            success_timestamp => DateTime->now->iso8601(),
        };

        $run->update_data($db, $result);
        $tx->commit;

        # The new studio's Stripe Customer and $0 subscription, without waiting for the next sweep.
        # Signup never depends on it: if the queue is down the sweep that recurs every five minutes does it,
        # so a failure is logged and swallowed. With no app registered (a script, a test) there is no log to write.
        my $minion;
        try { ( $minion = Registry::Job::MeterBillingSetup->minion )->enqueue( 'meter_billing_setup', [], { priority => 5 } ) }
        catch ($e) {
            $minion && $minion->app->log->warn(
                'TenantPayment: could not queue meter_billing_setup for the new tenant; the next sweep will: ' . ( $e =~ s/\s+\z//r ) );
        }

        return { next_step => 'complete', tenant_created => 1, %$result };
    }

    # The review page again, when the run's choice is no longer on offer: the
    # run now carries its offer's current version, if it has one, so the page
    # quotes those terms for the person to accept again.
    method _requote ( $db, $run ) {
        my $current = $db->query( q{
            SELECT n.id FROM registry.offer_versions o
              JOIN registry.offer_versions n ON n.offer_id = o.offer_id
             WHERE o.id::text = ? AND n.published_at IS NOT NULL AND n.superseded_at IS NULL
        }, $run->data->{selected_offer_version} // '' )->array;
        $run->update_data( $db, { selected_offer_version => $current && $current->[0] } );
        return {
            next_step => $self->id,
            errors    => [ 'The plan you chose has changed or is no longer offered. '
                         . 'Please choose a plan from the list and accept again.' ],
            data      => $self->prepare_payment_data( $db, $run ),
        };
    }

    # The result _provision_tenant stored for $run, when the tenant it names
    # exists: provisioning has already happened for this run.
    method _provisioned ( $db, $run ) {
        my $data = $run->data // {};
        return undef unless $data->{tenant} && !ref $data->{tenant}
            && Registry::DAO::Tenant->find( $db, { id => $data->{tenant} } );
        return { map { $_ => $data->{$_} }
                 qw( tenant organization_name subdomain admin_email success_timestamp ) };
    }

    # Provide data for the review page on GET requests.
    method prepare_template_data($db, $run, $params = {}) {
        Registry::DAO::WorkflowSteps::SignupPlace->refuse_off_platform($db);
        my $raw = $run->data || {};
        my @offers = map { $self->_offer_config($_) } platform_offers_to_tenants($db)->@*;

        return {
            %{ $self->prepare_payment_data($db, $run) },

            profile => {
                name          => $self->_name($raw) || undef,
                # The page names the URL the tenant is about to live at; it has
                # to be the one it gets.
                subdomain     => $self->_address( $db, $raw ),
                description   => $raw->{description},
                billing_email => $raw->{billing_email},
            },
            team => {
                admin => {
                    name     => $raw->{admin_name},
                    email    => $raw->{admin_email},
                    username => $raw->{admin_username},
                },
                team_members => $raw->{team_members} || [],
            },
            # Every offer to choose between, each quoted from its own version,
            # and the one preselected: what the run carries, else the first.
            offers      => \@offers,
            plan        => $self->get_subscription_config($db, $run),
            unavailable => @offers ? undef : SIGNUP_UNAVAILABLE,
            base_domain => Registry::Utility::BaseDomain::primary_base_domain(),
        };
    }

    # Rate limiting to prevent abuse
    method check_rate_limits($db, $run) {
        my $window_minutes = 15;
        my $max_attempts = 5;
        my $current_time = time();
        
        # Get recent attempts from workflow data
        my $recent_attempts = $run->data->{payment_attempts} || [];
        
        # Filter to only attempts within the time window
        my @recent = grep { 
            ($current_time - $_->{timestamp}) < ($window_minutes * 60) 
        } @$recent_attempts;
        
        if (@recent >= $max_attempts) {
            my $error_handler = Registry::Utility::ErrorHandler->new();
            return $error_handler->handle_system_error('rate_limit', 
                "Too many payment attempts. Please wait $window_minutes minutes before trying again.", {
                    attempts_count => scalar(@recent),
                    window_minutes => $window_minutes,
                    next_allowed_at => $recent[0]->{timestamp} + ($window_minutes * 60)
                });
        }
        
        # Record this attempt
        push @recent, { timestamp => $current_time, action => 'payment_attempt' };
        $run->update_data($db, { payment_attempts => \@recent });
        
        return;  # No rate limit hit
    }
}
