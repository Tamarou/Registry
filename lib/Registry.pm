# ABOUTME: Main Mojolicious application class for the Registry project
# ABOUTME: Defines application startup, route configuration, and authentication helpers
use 5.42.0;
use Object::Pad;
use Registry::DAO;
use Registry::Utility::BaseDomain ();
use Registry::Utility::ReturnTo ();
use Registry::Middleware::RateLimit;
use Registry::Terms;
use Registry::Controller::PagePreview;
use Registry::PageReader;
use Registry::Job::AttendanceCheck;
use Registry::Job::ContinueWorkflowRun;
use Registry::Job::DomainVerification;
use Registry::Job::ExpireEntitlements;
use Registry::Job::HeldRefunds;
use Registry::Job::InstalmentReconcile;
use Registry::Job::MeterBillingSetup;
use Registry::Job::ReportMeterEvents;
use Registry::Job::MissedPaymentGrace;
use Registry::Job::RefundPaidInstalment;
use Registry::Job::InstalmentSchedule;
use Registry::Job::SendNotifications;
use Registry::Job::SupersededRefund;
use Registry::Job::Recurring;
use Registry::Job::WaitlistOffers;
use Registry::Command::schema;
use Registry::Command::workflow;

class Registry :isa(Mojolicious) {
    our $VERSION = v0.001;
    use Sys::Hostname            qw( hostname );
    use Mojo::Util               qw( steady_time url_escape );
    use Registry::Guard          qw( guarded );
    use YAML::XS                 qw(Load);
    use Registry::Utility::Logger;
    use Registry::DAO::Entitlement;

    # What production depends on, what happens without it, and whether the value
    # is safe to print. Every consequence here was read out of the code rather
    # than assumed:
    #
    #   DB_URL                 Registry.pm's Pg helper falls back to
    #                          postgresql://localhost/registry -- a different
    #                          database, silently.
    #   BASE_URL               AccountCheck builds magic-link URLs with '' as
    #                          the base.
    #   STRIPE_SECRET_KEY      every priced payment (Payment, OneTimePayment)
    #                          is refused; only a $0 cart completes.
    #   STRIPE_WEBHOOK_SECRET  Webhooks refuses every delivery with a 500, so no
    #                          payment ever settles.
    #   STRIPE_CONNECT_WEBHOOK_SECRET  the Connect endpoint refuses every
    #                          delivery with a 500, so no event on a seller's
    #                          own account is settled.
    #   EMAIL_SENDER_TRANSPORT and the _HOST and _SASL_ names beside it: the
    #                          mail relay. Email::Sender reads them itself;
    #                          without them mail goes to a local mailer the
    #                          container does not have, or the relay refuses it.
    #   LOG_LEVEL              the per-request access line is at debug, so it is
    #                          not emitted. This is the one that started #459.
    #
    # web_only marks what only the web service uses: it answers the webhooks and
    # writes the access line. The worker is not asked for those.
    my @PRODUCTION_CONFIG = (
        { key => 'DB_URL', secret => 1,
          cost => 'the app falls back to postgresql://localhost/registry' },
        { key => 'BASE_URL',
          cost => 'magic-link URLs are built with an empty base' },
        { key => 'STRIPE_SECRET_KEY', secret => 1,
          cost => 'every priced payment is refused' },
        { key => 'STRIPE_WEBHOOK_SECRET', secret => 1, web_only => 1,
          cost => 'webhooks are refused, so no payment settles' },
        { key => 'STRIPE_CONNECT_WEBHOOK_SECRET', secret => 1, web_only => 1,
          cost => "Connect webhooks are refused, so no event on a seller's account settles" },
        { key => 'EMAIL_SENDER_TRANSPORT',
          cost => 'there is no mail relay, so no email is delivered' },
        { key => 'EMAIL_SENDER_TRANSPORT_HOST',
          cost => 'the mail relay is localhost, so no email is delivered' },
        # A provider may issue the username as a key, so it is treated as one.
        { key => 'EMAIL_SENDER_TRANSPORT_SASL_USERNAME', secret => 1,
          cost => 'the mail relay is not signed in to, so no email is delivered' },
        { key => 'EMAIL_SENDER_TRANSPORT_SASL_PASSWORD', secret => 1,
          cost => 'the mail relay cannot be signed in to, so no email is delivered' },
        { key => 'LOG_LEVEL', web_only => 1,
          cost => 'the per-request access line is not emitted' },
    );

    method _log_effective_configuration {
        return unless $self->mode eq 'production';

        my @effective;
        my @missing;

        # Unset is web, as in docker-entrypoint.sh.
        my $is_web = ( $ENV{SERVICE_TYPE} || 'web' ) eq 'web';

        for my $var (@PRODUCTION_CONFIG) {
            next if $var->{web_only} && !$is_web;

            my $value = $ENV{ $var->{key} };
            my $set   = defined $value && length $value;

            # A secret is reported present or absent, never echoed: this line
            # goes to a log store, and the point is to see WHETHER a variable
            # arrived, not what it says.
            push @effective, sprintf '%s=%s', $var->{key},
                !$set          ? 'unset'
              : $var->{secret} ? 'set'
              :                  $value;

            push @missing, $var unless $set;
        }

        $self->log->info( 'effective configuration: ' . join ' ', @effective );

        # One line per absence, naming the consequence. At error, because each
        # of these means the product quietly does something other than what it
        # is meant to -- and an operator scanning for errors is the only reader
        # there is until #426.
        $self->log->error(
            sprintf '%s is not set in production: %s', $_->{key}, $_->{cost} )
          for @missing;

        return;
    }

    # The paths the Claude connector uses: server to server, authenticated by
    # its own tokens, and always answered at the host's own tenant.
    my sub is_connector_path ($path) {
        return $path =~ m{\A/(?:mcp\z|oauth/|\.well-known/oauth-)};
    }

    # Each handler registered with add_page_handler, by name: the code the
    # renderer was given. Only add_page_handler writes it.
    field %page_handlers;

    # Registers a template handler with the check for authority in the page: a
    # template Registry::Guard::%PAGE_AUTHORITY lists is refused before it
    # renders, whether or not its file declares the guard. The renderer's own
    # add_handler skips it.
    # Two handlers are left alone: epl compiles what ep hands it and nothing
    # selects it by name, and csv writes data from the stash and never reads a page.
    method add_page_handler ( $handler_name, $code ) {
        $page_handlers{$handler_name} = sub ( $renderer, $c, $output, $options ) {
            # The template asked for, not its file name, which a variant or the handler's own name changes.
            my $guard = defined $options->{inline} ? undef : Registry::Guard::page_authority( $options->{template} );
            $c->page_requires($guard) if $guard;
            return $code->( $renderer, $c, $output, $options );
        };
        $self->renderer->add_handler( $handler_name => $page_handlers{$handler_name} );
        return $self;
    }

    # The sorted names of the handlers registered with add_page_handler, less
    # any the renderer has since been given other code for.
    method page_handlers {
        my $serving = $self->renderer->handlers;
        return sort grep { ( $serving->{$_} // '' ) eq $page_handlers{$_} } keys %page_handlers;
    }

    method startup {
        # Replace default Mojolicious logger with structured JSON logger.
        # Level defaults to the LOG_LEVEL environment variable, falling back to 'info'.
        $self->log(
            Registry::Utility::Logger->new(
                level => $ENV{LOG_LEVEL} // 'info'
            )
        );

        # Say out loud what this process is actually configured with.
        #
        # #459: LOG_LEVEL was committed to render.yaml, the deploy went live
        # with the code, the variable never arrived, and the access log stayed
        # dark for hours. Nothing was broken -- `LOG_LEVEL // 'info'` is a
        # legitimate default, so the feature simply did not happen, which is the
        # hardest kind of configuration failure to notice. A boot line that
        # states the EFFECTIVE value makes the discrepancy visible on the first
        # deploy instead of on the day somebody goes looking.
        $self->_log_effective_configuration;

        if ($ENV{MOJO_SECRET}) {
            $self->secrets( [$ENV{MOJO_SECRET}] );
        } elsif ($self->mode eq 'development') {
            $self->log->warn("MOJO_SECRET not set -- using hostname for development only");
            $self->secrets( [hostname] );
        } else {
            die "MOJO_SECRET environment variable is required in production";
        }

        # Keyed on the mode, not the request scheme, so a proxied or misspelt
        # mode fails closed. Lax keeps the session on the Stripe 3-D Secure
        # return and magic-link login, both top-level GETs. HttpOnly is Mojo's.
        $self->sessions->samesite('Lax');
        $self->sessions->secure(1) unless $self->mode =~ /\A(?:development|test)\z/;

        # Static asset URL prefix. When STATIC_URL is set, CSS/JS/images are
        # served from an external static site (e.g. Render static service or CDN).
        # When unset, assets are served from the app itself (same-origin).
        my $static_url = $ENV{STATIC_URL} // '';
        $self->helper( static_url => sub { $static_url } );

        # Configure proper UTF-8 handling
        $self->renderer->default_format('html');
        $self->renderer->encoding('UTF-8');

        # Add another namespace to load commands from
        push $self->commands->namespaces->@*, 'Registry::Command';

        # Setup Minion for background jobs
        $self->plugin('Minion' => {
            Pg => $ENV{DB_URL} || 'postgresql://localhost/registry'
        });

        # A running worker (`minion worker`) seeds the sweep chains too, after
        # its startup repair has failed any sweep a dead worker left behind,
        # so restarting only the worker restarts a stopped chain. `wait` is
        # emitted only by Minion::Worker->run, not by perform_jobs.
        $self->minion->on( worker => sub ( $, $worker ) {
            $worker->once( wait => sub { $self->setup_recurring_jobs } );
            # A sweep's child killed under a live worker is failed here, in the parent.
            # A chain whose worker died ("Worker went away", via backend->fail_job) emits no event and is not repaired here.
            $worker->on( dequeue => sub ( $, $job ) { Registry::Job::Recurring->reseed_if_failed( $self, $job ) } );
        } );

        # HTMX plugin provides is_htmx_request, htmx->res->push_url, etc.
        $self->plugin('Mojolicious::Plugin::HTMX');

        # Mojolicious's own handler of .ep files serves every page, include and
        # layout by name, so it goes back through the check.
        $self->add_page_handler( ep => $self->renderer->handlers->{ep} );

        # The theme's Markdown pages, which take the place of the .ep files of their names.
        $self->plugin('Registry::Plugin::Pages');

        # An HTMX request answers with the page's body alone, for every page:
        # HX-Request: true marks it, unless the request is boosted or restores
        # history, which swap the answer in for the whole document.
        $self->hook( before_dispatch => sub ($c) {
            $c->stash( _htmx_fragment => 1 )
                if $c->is_htmx_request
                && !$c->htmx->req->boosted
                && !$c->htmx->req->history_restore_request;
        } );

        # Both answers have one address. Without this a browser that goes Back to it
        # shows the fragment it kept as a page of its own, with no styles or menus.
        $self->hook( after_dispatch => sub ($c) {
            $c->res->headers->append( Vary => 'HX-Request, HX-Boosted, HX-History-Restore-Request' )
                if !$c->stash('mojo.static');
        } );

        # A fragment skips the page's wrapper, whichever way the template names
        # it (`% layout 'foo'` or `% extends 'layouts/foo'`); the stash values
        # given alongside (title and the like) are still set.
        for my $name (qw( layout extends )) {
            my $original = $self->renderer->helpers->{$name};
            $self->renderer->helpers->{$name} = sub ( $c, @args ) {
                return $original->( $c, @args ) unless @args && $c->stash('_htmx_fragment');
                my ( undef, @values ) = @args;
                $c->stash(@values) if @values;
                return;
            };
        }

        # Register background jobs
        Registry::Job::AttendanceCheck->register($self);
        Registry::Job::ContinueWorkflowRun->register($self);
        Registry::Job::DomainVerification->register($self);
        Registry::Job::ExpireEntitlements->register($self);
        Registry::Job::HeldRefunds->register($self);
        Registry::Job::InstalmentReconcile->register($self);
        Registry::Job::InstalmentSchedule->register($self);
        Registry::Job::MeterBillingSetup->register($self);
        Registry::Job::MissedPaymentGrace->register($self);
        Registry::Job::RefundPaidInstalment->register($self);
        Registry::Job::ReportMeterEvents->register($self);
        Registry::Job::SendNotifications->register($self);
        Registry::Job::SupersededRefund->register($self);
        Registry::Job::WaitlistOffers->register($self);

        # Register CSV renderer for data exports with Text::CSV_XS for proper escaping and streaming
        $self->renderer->add_handler(csv => sub ($renderer, $c, $output, $options) {
            use Text::CSV_XS;

            # The stash, not $options. Mojolicious hands a renderer its render
            # OPTIONS -- template, format, handler, encoding -- and the values a
            # controller passes to render() land in the stash. Reading them from
            # $options meant this handler never once saw its data in a real
            # request and always wrote the empty-export placeholder. The
            # renderer's own unit test passed because it called the handler
            # directly with a hand-built $options, which is the one arrangement
            # production never produces.
            my $data = $c->stash('csv') // $options->{csv} // [];
            my $chunk_size = $c->stash('chunk_size') // $options->{chunk_size} // 1000;
            my $stream = $c->stash('stream') // $options->{stream} // 0;

            # Handle empty data gracefully
            unless (@$data && ref $data->[0] eq 'HASH') {
                $$output = "No data available for export\n";
                return;
            }

            # A cell a spreadsheet would read as a formula (a name someone typed as =HYPERLINK(...)) is prefixed with
            # a quote, which the spreadsheet shows as text. shortcut: a negative number is quoted too; exports carry
            # none today, and a typed column would be the place to tell the two apart.
            my $cell = sub ($val) { !defined $val ? '' : $val =~ /\A[=+\-@\t\r]/ ? "'$val" : $val };

            # Create CSV object with proper configuration
            my $csv = Text::CSV_XS->new({
                binary => 1,
                auto_diag => 1,
                eol => "\n",
                sep_char => ',',
                quote_char => '"',
                escape_char => '"',
                always_quote => 1,
            });

            # Determine headers from first row (maintain consistent order)
            my @headers = sort keys %{$data->[0]};

            eval {
                if ($stream && @$data > $chunk_size) {
                    # For large datasets, use chunked streaming to prevent memory exhaustion
                    $csv->combine(@headers) or die "CSV error: " . $csv->error_diag;
                    $c->write_chunk($csv->string . "\n");

                    # Process data in chunks
                    for (my $i = 0; $i < @$data; $i += $chunk_size) {
                        my $end = $i + $chunk_size - 1;
                        $end = $#$data if $end > $#$data;

                        my $chunk_content = '';
                        for my $j ($i..$end) {
                            my $row = $data->[$j];
                            my @values = map { $cell->( $row->{$_} ) } @headers;

                            $csv->combine(@values) or die "CSV error: " . $csv->error_diag;
                            $chunk_content .= $csv->string . "\n";
                        }

                        $c->write_chunk($chunk_content);
                    }

                    # Finish streaming
                    $c->write_chunk('');
                    $$output = '';
                } else {
                    # For smaller datasets, use in-memory generation
                    my $csv_content = '';

                    # Generate header line
                    $csv->combine(@headers) or die "CSV error: " . $csv->error_diag;
                    $csv_content .= $csv->string . "\n";

                    # Generate data rows
                    for my $row (@$data) {
                        my @values = map { $cell->( $row->{$_} ) } @headers;

                        $csv->combine(@values) or die "CSV error: " . $csv->error_diag;
                        $csv_content .= $csv->string . "\n";
                    }

                    $$output = $csv_content;
                }
            };

            if ($@) {
                # Log error and provide user-friendly message
                $c->log->error("CSV export failed: $@");
                if ($stream) {
                    $c->write_chunk("Error generating CSV export: $@\n");
                    $c->write_chunk('');
                } else {
                    $$output = "Error generating CSV export: $@\n";
                }
            }
        });

        # The origin this request was made to: https in production, else the
        # request's scheme, with its Host and port. RFC 8414 and RFC 9728 want
        # the issuer and resource to be the URL the document was fetched from,
        # so no canonical_domain is substituted. The host already selected the
        # tenant (as-tenant is ignored on connector paths), and tokens bind to
        # the tenant, not to the host.
        $self->helper(
            connector_origin => sub ($c) {
                my $url    = $c->req->url->to_abs;
                my $scheme = $c->app->mode eq 'production' ? 'https' : $url->scheme;
                return "$scheme://" . $url->host_port;
            }
        );

        $self->helper(
            tenant => sub ($c, $explicit_tenant = undef) {
                # An explicit argument wins, and is returned before anything is
                # looked up: the lookups below go through $c->dao('registry'),
                # and the dao helper calls back here with that argument.
                # Tenant slugs must be safe SQL identifiers, here and below.
                my $slug_shape = qr/\A[a-z][a-z0-9_]{0,62}\z/;
                return $explicit_tenant =~ $slug_shape ? $explicit_tenant : 'registry'
                    if $explicit_tenant;

                # Worked out once per request.
                my ( $host_tenant, $source ) =
                    @{ $c->stash->{'registry.host_tenant'} //= [ $self->_host_tenant($c) ] };
                $host_tenant //= 'registry';

                # The X-As-Tenant header and the as-tenant cookie work only on the
                # platform's own address: an operator can act as any tenant, so a
                # script on one tenant's page must not be able to ask for another.
                # A host whose domain lookup failed, or that is somebody's
                # unverified domain, is not the platform's address either.
                #
                # They need a signed-in person who may act as that tenant (see
                # _acting_tenant_for): the value becomes __tenant_slug, which
                # selects the Postgres schema every query runs against and the
                # Stripe Connect account a charge is destined for.
                #
                # Never on a connector path: consent, codes and tokens bind to the
                # host's tenant, not to whichever one an operator is acting as.
                # Nor on a sessionless request (the logo): it is the host's tenant's, whoever asks.
                if (   $host_tenant eq 'registry'
                    && $source !~ /\A(?:unknown|unverified)\z/
                    && !$c->stash('registry.sessionless')
                    && !is_connector_path( $c->req->url->path->to_route )  # the decoded path, as the router matches
                    && ( $c->session('user_id') || $c->stash('current_user') ) ) {
                    my $cookie    = $c->req->cookie('as-tenant');    # an object, not its value
                    my $requested = $c->req->headers->header('X-As-Tenant')
                                 || ( $cookie ? $cookie->value : undef );
                    my $acting_as = $self->_acting_tenant_for( $c, $requested );
                    return $acting_as if $acting_as;
                }

                return 'registry' unless $host_tenant =~ $slug_shape;
                return $host_tenant if $host_tenant eq 'registry';

                # Defensive fallback (subdomain path only): if a subdomain-resolved
                # tenant has no Postgres schema, degrade to the registry/platform
                # site instead of letting a "relation does not exist" 500 escape.
                # A verified custom domain is deliberate and not second-guessed
                # here. Cache positive (schema-exists) results per process to
                # bound the catalog query to once per valid tenant; never cache a
                # miss, so a freshly provisioned schema is picked up on its next
                # request.
                return $host_tenant unless $source eq 'subdomain';
                state %schema_exists;
                unless ( $schema_exists{$host_tenant} ) {
                    my $found = eval {
                        my $registry_dao = $c->dao('registry');
                        $registry_dao->db->query(
                            'SELECT 1 FROM information_schema.schemata WHERE schema_name = ?',
                            $host_tenant
                        )->rows;
                    };
                    my $eval_err = $@;

                    if ($found) {
                        # Query succeeded and found the schema -- cache the hit.
                        $schema_exists{$host_tenant} = 1;
                    }
                    elsif ($eval_err) {
                        # The eval threw: a DB or infrastructure error, not a
                        # schema miss.  Log distinctly at ERROR so operators can
                        # tell "tenant schema genuinely absent" from "DB is down".
                        # Resilience is preserved either way (serve registry).
                        $c->app->log->error(
                            "schema-existence check failed for tenant '$host_tenant': $eval_err; serving registry");
                        return 'registry';
                    }
                    else {
                        # Query succeeded but returned 0 rows: schema genuinely absent.
                        $c->app->log->warn(
                            "tenant '$host_tenant' resolved but has no schema; serving registry");
                        return 'registry';
                    }
                }

                return $host_tenant;
            }
        );

        $self->helper(
            dao => sub ($c, $tenant = undef) {
                $tenant = $c->tenant($tenant);

                # Create new DAO for this tenant (no caching as per user preference)
                my $new = sub { Registry::DAO->new( url => $ENV{DB_URL}, schema => $tenant ) };
                return $new->() if !$c->stash('registry.for_connector');

                # While a page is written for the connector, nothing can be stored. One handle, which only reads, serves
                # the whole page.
                return $c->stash->{'registry.reading'}{$tenant} //= do {
                    my $dao = $new->();
                    $dao->read_only;
                    $dao;
                };
            }
        );

        # Holds what a template shows of a child, a family or a payer: <%= private_details begin %> ... <% end %>. In a
        # page for the Claude connector the block is not run, and an empty element that is marked stands in its place, so
        # nothing private is read or written whatever the HTML around it is like. Only Registry::Controller::Connector
        # sets what tells that, for as long as it writes the page. No parameter becomes a name with a dot in the stash.
        $self->helper(
            private_details => sub ( $c, $block ) {
                return $c->stash('registry.for_connector') ? Mojo::ByteStream->new('<span data-private></span>') : $block->();
            }
        );

        # The days from the first to the last, in words; one day is said once.
        $self->helper( day_range => sub ( $c, $first, $last ) {
            require Registry::DAO::Resource;
            return Registry::DAO::Resource->range_words( $first, $last );
        } );

        # A price of the program $id for the sessions @$sessions, as things are: { program, payments_ready, sessions }, the names of
        # those, for the page that a finished run stays on. Asked when that page is shown, since a person changes them after it.
        $self->helper( price_state => sub ( $c, $id, $sessions ) {
            my $db     = $c->dao->db;
            my $tenant = Registry::DAO::Tenant->find( $db, { slug => $c->tenant } );
            return {
                program        => scalar Registry::DAO::Project->find( $db, { id => $id } ),
                payments_ready => $tenant && $tenant->stripe_connect_ready,
                sessions       => [ map { my $session = Registry::DAO::Resource->find( $db, { id => $_ } ); $session ? $session->name_with_days($db) : () } @$sessions ],
            };
        } );

        # What the step had against the answer to $field, for a page that is written by hand: error_marks goes inside the tag of
        # the field, and error_of after it. Both are empty when nothing was wrong there. The list at the top is errors/_of_step.
        my $wrong_with = sub ( $c, $field ) {
            my ($error) = grep { ref && ( $_->{field} // '' ) eq $field } @{ $c->stash('errors') // [] };
            return $error && $error->{message};
        };
        $self->helper( error_marks => sub ( $c, $field ) {
            return Mojo::ByteStream->new( defined $c->$wrong_with($field) ? qq{ aria-invalid="true" aria-describedby="$field-error"} : '' );
        } );
        $self->helper( error_of => sub ( $c, $field ) {
            my $message = $c->$wrong_with($field) // return '';
            return $c->tag( small => ( id => "$field-error", class => 'error' ) => $message );
        } );

        # Where a location is, for a page that shows it as text: <%= location_address $line, $place %>. $line is the whole
        # address, which a screen shows. A page for the Claude connector gets the city and state of the hash $place alone,
        # because a location may be somebody's home. Without them the answer is empty, and the location's name has to do.
        # This is the one place that decides it. It leaves no mark, so a form around it can still be answered there.
        $self->helper(
            location_address => sub ( $c, $line, $place ) {
                return $line // '' unless $c->stash('registry.for_connector');
                return join ', ', grep { length } $place->@{qw( city state )};
            }
        );

        # The request tenant's brand (Registry::DAO::TenantBrand->brand), read once per request.
        # A host with no tenant row is the platform's, named as the sign-in mail names it.
        # A failed read is logged and falls back to the tenant's name (or the platform's),
        # because every page needs a brand, error pages included.
        $self->helper(
            brand => sub ($c) {
                return $c->stash->{'registry.brand'} //= do {
                    my %unset = ( logo_url => undef, accent => undef, accent_dark => undef );
                    my $tenant;
                    my $brand = eval {
                        my $db = $c->dao('registry')->db;
                        $tenant = Registry::DAO::Tenant->find( $db, { slug => $c->tenant } );
                        $tenant ? $tenant->brand($db) : { display_name => 'Registry', %unset };
                    };
                    $brand // do {
                        $c->app->log->error("Brand read failed; using the fallback name: $@");
                        { display_name => $tenant ? $tenant->name : 'Registry', %unset };
                    };
                };
            }
        );

        # Render.com Custom Domains API client, injected as a helper so tests
        # can replace it with a mock without touching production code.
        $self->helper(
            render_service => sub {
                require Registry::Service::Render;
                state $svc = Registry::Service::Render->new(
                    api_key    => $ENV{RENDER_API_KEY}    // '',
                    service_id => $ENV{RENDER_SERVICE_ID} // '',
                );
                return $svc;
            }
        );

        # Populate current_user stash from session or bearer token on every request
        #
        # Returns undef for a deactivated account, which is what revokes access.
        # Placed here rather than at each auth path because both of them -- API key
        # and session cookie -- funnel through this one sub, so this is the single
        # point that covers a cookie already in a browser, a bearer token already
        # issued, and anything added later that stashes a user the same way.
        #
        # The effect is that a deactivation lands on the offboarded person's very
        # next request, rather than whenever their session happens to expire. For
        # someone who has been walked out, "next request" is the only acceptable
        # answer.
        my $user_to_stash = sub ($user, %extra) {
            return undef unless $user->is_active;

            return {
                id        => $user->id,
                username  => $user->username,
                name      => $user->name,
                email     => $user->email,
                # The account's own kind, global. Never authority in a tenant:
                # that is 'role', below.
                user_type => $user->user_type,
                %extra,
            };
        };

        # 'role' is the user's role in the tenant this request acts on -- the
        # membership's (ADR 005, ruling 4), '' where they have none -- so that
        # everything reading $user->{role} reads the per-tenant answer.
        # Filled after the stash is set because tenant_role asks it.
        my $stash_user = sub ($c, $stashed) {
            $c->stash( current_user => $stashed, 'rate_limit.person' => $stashed->{id} );
            $stashed->{role} = $c->tenant_role // '';
            return $stashed;
        };

        # A logo is served to anyone and held by Render's edge cache, which holds
        # no response that sets a cookie. Mojolicious writes the session cookie
        # back whenever anything reads the session (rolling its expiry), and
        # hooks read it before any route is chosen, so route order cannot keep
        # it out. The request is marked here, in the outermost hook this app
        # registers (before the rate limiter's), and every hook that reads the
        # session skips a marked request.
        #
        # A file under public/, served to a GET or HEAD, is marked too. Its
        # response would otherwise write back the session the request carried,
        # and a request sent before sign-in and answered after it (the sign-in
        # page's favicon, queued behind the sign-in POST) would put back the
        # signed-out session over the one the sign-in just set.
        #
        # The predicate is Mojolicious::Static::dispatch and serve's rule, step for
        # step, so it marks exactly the requests the static dispatcher answers: GET
        # or HEAD, the stash's path when one is set, canonicalised, no leading ../
        # and no backslash, under the static prefix when one is set, naming a file.
        my $static_file = sub ($c) {
            my $req = $c->req;
            return 0 unless $req->method eq 'GET' || $req->method eq 'HEAD';
            my $static = $c->app->static;
            my $path   = $c->stash->{path} ? $req->url->path->new( $c->stash->{path} ) : $req->url->path->clone;
            my @parts  = @{ $path->canonicalize->parts } or return 0;
            my $rel    = join '/', @parts;
            return 0 if $rel =~ m{\A\.\./|\\};
            if ( my $prefix = $static->prefix ) {
                $rel = "/$rel";
                return 0 unless $rel =~ s{\A\Q$prefix\E/}{};
            }
            return $static->file($rel) ? 1 : 0;
        };
        # A request of a great many small parts is refused before anything reads it.
        # A form of millions of fields, or JSON of as many lists, fits in the size
        # that a request may have, but took 15 seconds and over 2 GB to read, for
        # anyone who sent it, signed in or not. So its separators are counted first,
        # which takes no time. No Content-Type is trusted for this. Text in a form
        # does not count: it arrives with its separators encoded. Mojolicious
        # itself limits the parts of a multipart form, which is how a file comes.
        #
        # Mojolicious reads a body that calls itself a stream of events while it
        # arrives, before any hook, event by event, also in a part of a form. No
        # page takes one, so it loses its type and is read as a text like any other.
        $self->hook(
            after_build_tx => sub ( $tx, $app ) {
                my $read_as_text = sub ($content) { $content->headers->remove('Content-Type') if $content->is_sse };
                my $content      = $tx->req->content;
                $content->on( body    => $read_as_text );
                $content->on( upgrade => sub ( $, $multipart ) {
                    # A part may call itself one too, and no form of ours has parts within parts.
                    $multipart->on( part => sub ( $, $part ) { $part->auto_upgrade(0)->on( body => $read_as_text ) } );
                } );
            }
        );
        # Registered before every other around_dispatch hook, so it runs first.
        my $MOST_PARTS = 10_000;
        $self->hook(
            around_dispatch => sub ( $next, $c ) {
                my $content = $c->req->content;
                return $next->() if $content->is_multipart || $content->body_size <= $MOST_PARTS;
                return $next->() if $content->asset->slurp =~ tr/&,[{// <= $MOST_PARTS;
                $c->app->log->warn( 'Refused a request of too many parts: ' . $content->body_size . ' bytes' );
                $c->render( text => 'This request has too many parts.', status => 413 );
            }
        );

        $self->hook(
            around_dispatch => sub ( $next, $c ) {
                $c->stash( 'registry.sessionless' => 1 )
                    if $c->req->url->path->to_route =~ m{\A/brand/logo/} || $c->$static_file;
                $next->();
            }
        );

        $self->hook(
            before_dispatch => sub ($c) {
                # 0. HTTPS redirect in production
                if ($self->mode eq 'production') {
                    my $proto = $c->req->headers->header('X-Forwarded-Proto') // '';
                    if ($proto eq 'http') {
                        my $url = $c->req->url->to_abs;
                        $url->scheme('https');
                        $c->redirect_to($url);
                        return;
                    }
                }

                # Public and sessionless (above): no user to load.
                return if $c->stash('registry.sessionless');

                # 1. Bearer token auth (API keys)
                my $auth_header = $c->req->headers->authorization // '';
                if ($auth_header =~ /^Bearer\s+(.+)$/i) {
                    my $token = $1;
                    try {
                        # An OAuth token authenticates /mcp and nothing else. On /mcp a token that fails
                        # leaves the request anonymous, so the SDK answers with its resource_metadata challenge.
                        # Any other bearer at /mcp is anonymous too, so it gets the same challenge.
                        if ( !( $token =~ /\Aro[acr]_/ ) && $c->req->url->path->to_route eq '/mcp' ) {
                            # Only counted: a key never authenticates here, but a wrong one still has an owner or has none.
                            require Registry::DAO::ApiKey;
                            my $key = Registry::DAO::ApiKey->find_by_plaintext( $c->dao->db, $token );
                            $c->stash( $key ? ( 'rate_limit.person' => $key->user_id ) : ( 'rate_limit.bad_credential' => 1 ) );
                            return;
                        }
                        if ( $token =~ /\Aro[acr]_/ ) {
                            return $c->render(
                                json   => { error => 'This token is only accepted at /mcp' },
                                status => 401
                            ) unless $c->req->url->path->to_route eq '/mcp';
                            require Registry::DAO::OAuthToken;
                            my $registry = $c->dao('registry');
                            my $tenant   = Registry::DAO::Tenant->find( $registry->db, { slug => $c->tenant } );
                            my $dao      = $c->dao;    # held: the handle dies with its DAO. Tokens live in the tenant's schema.
                            my $oauth    = $tenant && Registry::DAO::OAuthToken->authenticate( $dao->db, $token, $tenant->id );
                            # Counted against the person behind the token, live or not; only an unknown one is the address's.
                            my $owner = $oauth ? $oauth->user_id : Registry::DAO::OAuthToken->owner_of( $dao->db, $token );
                            $c->stash( defined $owner ? ( 'rate_limit.person' => $owner ) : ( 'rate_limit.bad_credential' => 1 ) );
                            my $user     = $oauth  && Registry::DAO::User->find( $dao->db, { id => $oauth->user_id } );
                            my $stashed  = $user   && $user_to_stash->( $user, oauth_token => $oauth );
                            $stash_user->( $c, $stashed ) if $stashed;
                            return;
                        }
                        require Registry::DAO::ApiKey;
                        my $dao = $c->dao;
                        my $api_key = Registry::DAO::ApiKey->find_by_plaintext($dao->db, $token);
                        $c->stash( $api_key ? ( 'rate_limit.person' => $api_key->user_id ) : ( 'rate_limit.bad_credential' => 1 ) );

                        if ($api_key && !$api_key->is_expired) {
                            my $user = Registry::DAO::User->find($dao->db, { id => $api_key->user_id });
                            if ($user) {
                                $api_key->touch($dao->db);
                                my $stashed = $user_to_stash->($user, api_key => $api_key);
                                $stash_user->( $c, $stashed ) if $stashed;
                                return;  # Skip session check
                            }
                        }

                        # Invalid or expired key -- always reject when a Bearer
                        # token was explicitly presented, regardless of client type.
                        if (   $c->req->headers->header('X-Requested-With')
                            || ( $c->req->headers->accept // '' ) =~ m{application/json} )
                        {
                            $c->render(
                                json   => { error => 'Invalid or expired API key' },
                                status => 401
                            );
                        }
                        else {
                            $c->render(
                                text   => 'Invalid or expired API key',
                                status => 401
                            );
                        }
                        return;
                    }
                    catch ($e) {
                        $c->app->log->warn("Bearer token auth failed: $e");
                        # DB or parsing error with an explicit Bearer token --
                        # do not fall through to session auth.
                        $c->render(text => 'Authentication error', status => 500);
                        return;
                    }
                }

                # 2. Session cookie auth (existing logic)
                my $user_id = $c->session('user_id');
                return unless $user_id;

                try {
                    my $dao  = $c->dao;
                    my $user = Registry::DAO::User->find( $dao->db, { id => $user_id } );
                    if ($user) {
                        my $stashed = $user_to_stash->($user);
                        if ($stashed) {
                            $stash_user->( $c, $stashed );
                        }
                        else {
                            # Deactivated while signed in. Clear the session too, so
                            # the next request does not repeat this lookup and so
                            # anything reading session('user_id') directly agrees
                            # with current_user.
                            delete $c->session->{user_id};
                        }
                    }
                }
                catch ($e) {
                    $c->app->log->warn("Failed to load current_user from session: $e");
                }
            }
        );

        # Wire per-request log correlation context so every JSON log line carries
        # request_id, user_id, and tenant_id for distributed tracing / log analysis.
        # Registered after the user-loading hook above so current_user is known.
        # set_context replaces context each request, so stale context cannot leak
        # across requests even if after_dispatch is skipped on error.
        $self->hook(
            before_dispatch => sub ($c) {
                # Stamped here so the access line can report how long the
                # request took. Nothing else measures a request end to end:
                # #428 is a journey that takes three minutes with no way to say
                # which of its requests spent them. steady_time, not time, so a
                # clock adjustment mid-request cannot produce a negative
                # duration.
                $c->stash( request_started => steady_time );

                $c->app->log->set_context({
                    request_id => $c->req->request_id,
                    user_id    => $c->stash('registry.sessionless') ? undef : $c->session('user_id'),
                    tenant_id  => $c->tenant,
                }) if $c->app->log->can('set_context');
            }
        );

        # The request path as it is safe to write down.
        #
        # The real path, not the matched route pattern: /:workflow/:run/:step
        # would collapse every page of every funnel into one line, and which
        # workflow and which step is the entire signal this line exists for. The
        # run id is what stitches a visitor's requests into a single journey.
        #
        # But one of those paths is a credential. GET /auth/magic/:token is
        # still redeemable when this line is written -- that request only renders
        # the confirmation page, and the POST after it establishes the session --
        # so logging it verbatim puts a working login in the log store for as
        # long as the token lives. Logger's _redact cannot help: it knows
        # key=value shapes and card-like digit runs, not path segments.
        #
        # Masked by capture NAME rather than by matching the path against a list
        # of routes, so a route added later with a :token placeholder is covered
        # without anybody remembering that this line exists.
        my sub loggable_path ($c) {
            my $path = $c->req->url->path->to_string;

            for my $captures ( @{ $c->match->stack // [] } ) {
                for my $name ( grep { /token/ } keys %$captures ) {
                    my $value = $captures->{$name};
                    next unless defined $value && length $value;
                    $path =~ s/\Q$value\E/[REDACTED]/g;
                }
            }

            return $path;
        }

        $self->hook(
            after_dispatch => sub ($c) {
                # Emit a structured access log line while context is still set,
                # so every request produces at least one line carrying request_id,
                # user_id, and tenant_id for correlation in log analysis tools.
                # '-' rather than 0 when the stamp is missing: a request
                # that bypassed before_dispatch has an unknown duration, and a
                # zero would average into the percentiles as a fast one.
                my $started = $c->stash('request_started');

                # Render probes /health every five seconds, which at debug is
                # some seventeen thousand lines a day saying the service is up
                # -- something Render already reports on its own. Logged, that
                # becomes the whole log and buries the requests somebody
                # actually made: measured at eleven health checks to one real
                # request on the day the level was turned up.
                #
                # Skipped by not logging rather than by returning early: the
                # context still has to be cleared below.
                my $is_health_probe = $c->req->url->path eq '/health';

                $c->app->log->debug(
                    sprintf '%s %s %s %s',
                        $c->req->method,
                        loggable_path($c),
                        $c->res->code // 0,
                        defined $started
                            ? sprintf( '%.0fms', ( steady_time - $started ) * 1000 )
                            : '-',
                ) if !$is_health_probe && $c->app->log->can('set_context');

                $c->app->log->clear_context()
                    if $c->app->log->can('clear_context');
            }
        );

        # Helper: the rate the platform quotes, as a percent (2.5), for the
        # storefront and signup copy; undef when it cannot name exactly one
        # published offer, so a page quotes no rate rather than a default. The
        # page stays quiet; the log says why the rate is hidden.
        $self->helper(
            platform_rate_percent => sub ($c) {
                require Registry::PriceOps::RevenueShare;
                my $percent = eval {
                    Registry::PriceOps::RevenueShare::platform_offered_percent(
                        $c->dao('registry')->db );
                };
                if ( my $err = $@ ) {
                    $err =~ s/\s+/ /g;
                    $c->app->log->warn("Platform rate hidden from the page: $err");
                }
                return $percent;
            }
        );

        # Helper: require an authenticated session.
        # Redirects browsers to login; sends 401 JSON to API clients.
        # Returns true if authenticated, false (and terminates dispatch) otherwise.
        $self->helper(
            require_auth => sub ($c) {
                return 1 if $c->stash('current_user');

                # JSON / XHR clients get a 401 JSON response
                if (   $c->req->headers->header('X-Requested-With')
                    || ( $c->req->headers->accept // '' ) =~ m{application/json} )
                {
                    $c->render(
                        json   => { error => 'Authentication required' },
                        status => 401
                    );
                    return 0;
                }

                # Browser clients get redirected to the login workflow
                $c->redirect_to('/auth/login');
                return 0;
            }
        );

        # Helper: the signed-in user's role in the current tenant, or undef.
        # Asked of the data on every call rather than read from the session,
        # which carries the global user_type. See
        # Registry::DAO::Tenant::role_in. The invented person of a preview is in
        # no table: only Registry::Controller::PagePreview sets their role, for
        # as long as it writes the page. No parameter becomes a name with a dot
        # in the stash.
        $self->helper(
            tenant_role => sub ($c) {
                my $user = $c->stash('current_user');
                return undef unless ref $user;
                my $made_up = $c->stash('registry.made_up_role');
                return $made_up if defined $made_up;
                require Registry::DAO::Tenant;
                return Registry::DAO::Tenant->role_in(
                    $c->dao('registry')->db, $c->tenant, $user->{id} );
            }
        );

        # Who is asking, as the guard predicates read it: the signed-in user
        # (or undef), their role in this request's tenant, and that tenant's
        # slug. See Registry::Guard.
        $self->helper(
            requester => sub ($c) {
                my $user = $c->stash('current_user');
                return {
                    user   => ref $user ? $user : undef,
                    role   => ref $user ? $c->tenant_role : undef,
                    tenant => $c->tenant,
                };
            }
        );

        # The guard predicates, asked for this request's requester unless one
        # is passed. They answer 1 or 0 and never render.
        $self->helper( allows => sub ( $c, $name, $requester = $c->requester ) {
            return Registry::Guard::predicate($name)->( $c->dao('registry')->db, $requester );
        } );
        $self->helper( has_role => sub ( $c, @roles ) {
            return Registry::Guard::has_role( $c->dao('registry')->db, $c->requester, @roles );
        } );
        $self->helper( is_platform_admin   => sub ($c) { $c->allows('platform_admin') } );
        $self->helper( is_operator         => sub ($c) { $c->allows('operator') } );
        $self->helper( request_on_platform => sub ($c) { $c->allows('request_on_platform') } );

        # The refusal every guard renders for a requester it does not admit:
        # 403, as JSON to a JSON or XHR client, otherwise the 403 page
        # (errors/forbidden) in the shell, or alone to an htmx request, which
        # already sits in a page and swaps it in where the request's content
        # would have gone (layouts/app's htmx-config swaps a 403); no reload,
        # which a refused panel would repeat. None of a refused page's own choices (handler,
        # layout, title, content blocks) reach it. 403 rather than 404 on the
        # platform's screens too: hiding a route from a signed-in tenant admin
        # buys nothing, since they can read the same refusal from the status
        # code either way. Returns 0.
        $self->helper(
            render_forbidden => sub ($c) {
                my $headers = $c->req->headers;
                if ( $headers->header('X-Requested-With') || ( $headers->accept // '' ) =~ m{application/json} ) {
                    $c->render( json => { error => 'Forbidden' }, status => 403 );
                    return 0;
                }
                delete $c->stash->@{qw( handler layout extends title mojo.content )};
                $c->render( template => 'errors/forbidden', format => 'html', status => 403,
                    layout => $headers->header('HX-Request') ? undef : 'app' );
                return 0;
            }
        );

        # Did a page of this very address send the request, by its Origin or else its Referer: the same
        # scheme, host and port? One that names neither, or `null`, did not.
        $self->helper(
            is_from_here => sub ($c) {
                my $headers = $c->req->headers;
                my $from    = $headers->origin || $headers->referrer or return 0;
                my ( $src, $own ) = ( Mojo::URL->new($from), $c->req->url->to_abs );
                return 0 if lc( $src->host // '' ) ne lc( $own->host // '' );
                return 0 if ( $src->port // '' ) ne ( $own->port // '' );
                return ( $src->scheme // '' ) eq ( $own->scheme // '' ) ? 1 : 0;
            }
        );

        # The refusal of a request whose CSRF token does not hold, most often a form sent after its session had gone:
        # 403, as a page, as a fragment to htmx, and as JSON to a script. It shows nothing of what was sent, and
        # begins no session. The ways on are paths of this site: the page that the form was on, by the Referer of
        # a request from this very address, and the sign-in, which leads back there and checks it again.
        $self->helper(
            render_session_ended => sub ($c) {
                my $headers = $c->req->headers;
                my $user    = $c->stash('current_user');
                # Not no-store: Forward, after Back for the text, must find this page again.
                $c->res->headers->cache_control('private');

                my %refused = ( why => $c->req->is_limit_exceeded ? 'too_long' : !$c->is_from_here ? 'elsewhere'
                    : $user || defined $c->session->{csrf_token} ? 'unmatched' : 'ended' );
                my $page = $c->is_from_here && $headers->referrer
                    ? Registry::Utility::ReturnTo::safe( Mojo::URL->new( $headers->referrer )->path_query ) : undef;
                if ( defined $page ) {
                    $refused{again} = $page;
                    # A visitor's run opens to the session that began it, and to no other.
                    if ( !$user && $page =~ m{\A/([a-z0-9][a-z0-9_-]*)/([0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})/}
                        && !grep { $_ eq $2 } @{ $c->session->{workflow_runs} // [] } ) {
                        @refused{qw( again is_start )} = ( "/$1", 1 );
                    }
                    $refused{sign_in} = '/auth/login' . ( $page =~ m{\A/auth/} ? '' : '?return_to=' . url_escape($page) )
                        if !$user && $page !~ m{\A/auth/login\b};
                }

                my $is_htmx = $headers->header('HX-Request');
                if ( $headers->header('X-Requested-With')
                    || ( $headers->accept // '' ) =~ m{application/json}
                    || ( $headers->content_type // '' ) =~ m{\Aapplication/json\b}
                    || ( !$is_htmx && ( $headers->header('Sec-Fetch-Dest') // '' ) eq 'empty' ) )    # a script's fetch
                {
                    my $why = { ended => 'Your session has ended, so nothing was saved.', unmatched => 'This could not be matched to your session, so nothing was saved.' }->{ $refused{why} }
                        // 'This could not be taken, so nothing was saved.';
                    return $c->render( json => { error => "$why Load the page again." }, status => 403 );
                }
                my $is_fragment = $c->stash('_htmx_fragment') ? 1 : 0;
                $c->render( template => $is_fragment ? 'errors/_session_ended' : 'errors/session_ended',
                    format => 'html', status => 403, refused => \%refused, is_fragment => $is_fragment );
            }
        );

        # A save of the page editor whose sign-in ended reaches no step, and the typed text is nowhere else. So the
        # refusal shows it, to copy: status 403, true. The editor's other buttons send no text, and are told that nothing
        # was changed. For any other request it does nothing and returns false. Asked wherever such a request can end; $opt{run_is_not_theirs} when the reason is that. Anyone may ask, signed in or not:
        # the page holds nothing that saves, begins no session, and is given to a form of this address only.
        $self->helper(
            typed_text_back => sub ( $c, %opt ) {
                my $req = $c->req;
                return 0 if $req->method ne 'POST' || $req->url->path->to_route !~ m{\A/page-editor/} || !$c->is_from_here;

                # The end of a request that is too long never came, and `do` is the last field of the form.
                my $is_cut = $req->is_limit_exceeded;
                my $do      = $is_cut ? 'save' : $req->param('do') // '';
                my $is_save = $do eq 'save';
                return 0 if !$is_save && !grep { $do eq $_ } qw( put-back start-again use-shipped use-own );
                my $text = $is_cut || !$is_save ? undef : $req->param('source');
                return 0 if $is_save && !$is_cut && !defined $text;

                # As long as a page may be, a line end counted once. What cannot be shown is dropped before anything goes
                # through it: twice as much and one more is always too long, however its lines end.
                my $most    = 102_400;
                my $is_more = 0;
                if ( defined $text ) {
                    $text    = Registry::PageReader->with_lf( substr $text, 0, 2 * $most + 1 );
                    $is_more = length $text > $most;
                    $text    = substr $text, 0, $most;
                }
                my $why = !$c->stash('current_user') ? 'signed_out'
                  : !$c->has_role('admin')           ? 'no_admin'
                  : $opt{run_is_not_theirs}          ? 'other'
                  :                                    'signed_out';    # the token ended
                $c->res->headers->cache_control('no-store');
                $c->render( template => 'page-editor/ended', format => 'html', status => 403,
                    ended => { why => $why, is_save => $is_save, text => $text, is_more => $is_more } );
                return 1;
            }
        );

        # The rendering wrapper around the named guard $name: sign-in first
        # (require_auth), then the predicate, rendering the refusal on false.
        # An unknown name dies rather than admits. guarded('name') is this as
        # an `under` callback.
        $self->helper(
            require_guard => sub ( $c, $name ) {
                my $predicate = Registry::Guard::predicate($name);
                return 0 unless $c->require_auth;
                return 1 if $predicate->( $c->dao('registry')->db, $c->requester );
                return $c->render_forbidden;
            }
        );

        # require_auth, then one of the given roles in the current tenant --
        # the membership's, not the global user_type (ADR 005, ruling 4).
        $self->helper(
            require_role => sub ( $c, @allowed_roles ) {
                return 0 unless $c->require_auth;
                return 1 if $c->has_role(@allowed_roles);
                return $c->render_forbidden;
            }
        );

        # Is this Alex? Membership of the platform tenant with the admin role,
        # not a user_type: Morgan running a tenant is every bit as much an
        # 'admin' as Alex. See Registry::DAO::Tenant::is_platform_admin.
        $self->helper( require_platform_admin => sub ($c) { $c->require_guard('platform_admin') } );

        # May this user use the operator right? The surfaces that cross tenants
        # -- the job queue, every tenant's arguments included, and the
        # cross-tenant revenue view -- are one resource held by a tenant like
        # any other, usable by that tenant's admins. Asked of the data, never of
        # the platform's slug or id, so removing the platform's holding refuses
        # even Alex. See Registry::DAO::Tenant::admin_of_holder.
        $self->helper( require_operator => sub ($c) { $c->require_guard('operator') } );

        # Who the request's run is for, on the meter and for can_run's audience: the signed-in user's role in
        # this tenant is admin or staff -> staff; no role here but an operator acting as this
        # tenant -> operator (support work); any other signed-in user -> parent; nobody -> anonymous.
        # Derived from the session alone, never from a parameter: a parent who posts started_by=staff is
        # still a parent. A requester the server built (see the requester helper) is asked instead of the
        # stash when passed: sign-in resolves a home before it stashes anyone.
        $self->helper(
            started_by => sub ( $c, $requester = undef ) {
                my $user = $requester ? $requester->{user} : $c->stash('current_user');
                return 'anonymous' unless ref $user;
                my $role = ( $requester ? $requester->{role} : $user->{role} ) // '';
                return 'staff' if $role =~ /\A(?:admin|staff)\z/;
                return 'operator' if $role eq ''
                    && Registry::DAO::Tenant->admin_of_holder( $c->dao('registry')->db, $user->{id}, 'operator' );
                return 'parent';
            }
        );

        # Answers a request whose workflow the runner holds no live right to: 403 with the plan copy, as JSON
        # to a client asking for it. A start the run refuses (a lapse between gate and start) comes here too.
        $self->helper(
            render_not_included => sub ($c) {
                my $copy = $Registry::DAO::WorkflowRun::REFUSAL;
                if (   $c->req->headers->header('X-Requested-With')
                    || ( $c->req->headers->accept // '' ) =~ m{application/json} )
                {
                    return $c->render( json => { error => $copy }, status => 403 );
                }
                # To htmx, the page without the shell: the shell's htmx config swaps a 403 where the content would
                # have gone. No HX-Refresh, which would have a refused load-triggered panel request itself forever.
                delete $c->stash->@{qw( handler layout extends title mojo.content )};
                return $c->render( template => 'workflow-not-included', format => 'html', status => 403, message => $copy,
                    layout => $c->req->headers->header('HX-Request') ? undef : 'app' );
            }
        );
        # A page's declaration of whose authority it needs: `% page_requires
        # 'operator';` as a template's first line. Throws a Registry::Refusal
        # when this request's requester fails the named guard (an unknown name
        # refuses), never rendering from inside the template; around_action
        # renders the refusal with none of the page. Returns '' otherwise.
        $self->helper(
            page_requires => sub ( $c, $name ) {
                my $refusal = Registry::Guard::refusal( $c->dao('registry')->db, $c->requester, $name );
                if ($refusal) {
                    $c->app->log->error("page_requires names no guard '@{[ $name // '' ]}'")
                        unless defined $name && exists $Registry::Guard::GUARD{$name};
                    die $refusal;
                }
                return '';
            }
        );

        # A refusal thrown anywhere in an action (a page's page_requires, a
        # step's authority check) renders the guard refusal; a plan refusal its
        # plan page. Only these classes: any other error stays the error it is.
        $self->hook(
            around_action => sub ( $next, $c, $action, $last ) {
                my $out = eval { $next->() };
                if ( my $e = $@ ) {
                    if ( ref $e && $e isa Registry::Refusal ) {
                        $c->render_forbidden;
                        return undef;
                    }
                    die $e unless ref $e && $e isa Registry::DAO::WorkflowRun::NotIncluded;
                    $c->render_not_included;
                    return undef;
                }
                return $out;
            }
        );

        # Does this GET only resume the visitor's own unfinished run of $slug (what the workflow controller's
        # _find_or_create_run would find in their session)? Such a visit starts nothing, so it is held to
        # the right a step is, not to the allowance its own start spent.
        $self->helper(
            resumes_run => sub ( $c, $slug ) {
                return 0 unless $c->req->method eq 'GET';
                my $id = $c->session("workflow_run_$slug") or return 0;
                my $run = eval { $c->dao->find( 'Registry::DAO::WorkflowRun', { id => $id } ) } or return 0;
                return $run->resumable( $c->dao->db );
            }
        );

        # The holding and the run right of may_start_workflows for each of @$workflows, { slug => its answer }, for $requester
        # or, when undef, the signed-in user. An error refuses: when all were asked at once, each is then asked by itself,
        # so that it refuses only its own.
        my $may_run_here = sub ( $c, $workflows, $requester = undef ) {
            my $ask = sub (@asked) {
                my $registry = $c->dao('registry');    # held, as $dao is: a handle is of its DAO
                my $tenant   = Registry::DAO::Tenant->find( $registry->db, { slug => $c->tenant } )
                    or die "no tenant '@{[ $c->tenant // '' ]}'\n";
                my ( %answer, %holds, @able );
                for my $workflow (@asked) {
                    my $held = $workflow->requires_holding;
                    if ( defined $held && !( $holds{$held} //= Registry::DAO::Tenant->holds( $registry->db, $tenant->id, $held ) ) ) {
                        $answer{ $workflow->slug } = [ 0, 'holding' ];
                    }
                    else { push @able, $workflow }
                }
                return \%answer if !@able;
                my $user  = $requester ? $requester->{user} : $c->stash('current_user');
                my $dao   = $c->dao;
                my $right = Registry::DAO::Workflow->can_run_each( $dao->db, \@able, {
                    tenant_id  => $tenant->id,
                    user_id    => ref $user ? $user->{id} : undef,
                    started_by => $c->started_by($requester),
                } );
                for my $slug ( keys %$right ) {
                    my ( $holds, $why ) = $right->{$slug}->@*;
                    $answer{$slug} = $holds ? [1] : [ 0, $why // 'no_right' ];
                }
                return \%answer;
            };
            my $all = @$workflows > 1 && eval { $ask->(@$workflows) };
            return $all if $all;
            my %answer;
            for my $workflow (@$workflows) {
                my $slug = $workflow->slug;
                my $one  = eval { $ask->($workflow) };
                $c->app->log->error("run entitlement lookup for '$slug' failed: $@") if !$one;
                $answer{$slug} = $one ? $one->{$slug} : [ 0, 'no_right' ];
            }
            return \%answer;
        };

        # May this request start a run of $slug? The fresh-start decision, asked without rendering, so
        # the gate below and every menu entry ask the same thing. In list context (1), or (0, $why):
        #   unknown         no row in this tenant's own schema (never registry's row instead), or a row
        #                   with no roles and no public mark: closed by default;
        #   background      the row's first step's metadata has background: true (Workflow->background):
        #                   a job or endpoint starts its runs, so no request may, whoever asks;
        #   role            the row's roles do not admit the requester's role here, and it is not public;
        #   disabled        the tenant's copy is disabled;
        #   holding         the row requires_holding a resource this request's tenant does not hold.
        #                   Public does not bypass it;
        #   no_right, allowance_spent
        #                   Workflow->can_run refuses: no live right, or one whose allowance is spent;
        #   authority       everything above admits, but a shipped page under $slug declares a guard the
        #                   requester fails (Registry::Guard::%PAGE_AUTHORITY). Whoever authored the
        #                   row, and whatever its classes: the slug picks the pages, so their authority
        #                   holds before any step runs. Public does not bypass it.
        # Any lookup that errors refuses as no_right. In scalar context, true or false. The answer is
        # remembered per slug (and per $requester when one is passed) for the rest of this request
        # only, in the stash.
        # $requester (see the requester helper) asks for someone other than the signed-in user, in
        # this request's tenant: sign-in, before it stashes them. A requester for any other tenant is
        # refused as role.
        #
        # may_start_workflows asks of several, and gives { slug => [ what may_start_workflow gives in list context ] }. What
        # they have in common is asked once, so that a list of all workflows costs about what one does.
        $self->helper(
            may_start_workflows => sub ( $c, $slugs, $requester = undef ) {
                my $who = !$requester ? '' : join "\0", 'requester',
                    map { $_ // '' } ( ref $requester->{user} eq 'HASH' ? $requester->{user}{id} : undef ),
                    $requester->{role}, $requester->{tenant};
                my $memo  = $c->stash->{'registry.may_start_workflow'}{$who} //= {};
                my %asked = map { $_ // '' => 1 } @$slugs;
                if ( my @new = sort grep { !$memo->{$_} } keys %asked ) {
                    my $asker     = $requester // $c->requester;
                    my $elsewhere = ( $asker->{tenant} // '' ) ne ( $c->tenant // '' );
                    my $dao       = $c->dao;    # held: a handle is of its DAO
                    my @named     = grep { length } @new;
                    my %workflow  = map { $_->slug => $_ } @named ? Registry::DAO::Workflow->find_for_gate( $dao->db, @named ) : ();
                    my ( %run, @to_run );
                    for my $key (@new) {
                        my $workflow = $workflow{$key};
                        my $roles    = $workflow && $workflow->roles;
                        $run{$key} = !$workflow                             ? [ 0, 'unknown' ]
                          : $workflow->background( $dao->db )             ? [ 0, 'background' ]
                          : !$workflow->public && !( $roles && @$roles )  ? [ 0, 'unknown' ]
                          : $elsewhere                                    ? [ 0, 'role' ]
                          : !$workflow->public && !Registry::Guard::has_role( $dao->db, $asker, @$roles )
                                                                          ? [ 0, 'role' ]
                          : $workflow->disabled_at                        ? [ 0, 'disabled' ]
                          :                                                 undef;
                        push @to_run, $workflow if !$run{$key};
                    }
                    %run = ( %run, $c->$may_run_here( \@to_run, $requester )->%* ) if @to_run;

                    # Asked of a spent allowance too, which a run already started gets past. Nothing is remembered before
                    # this is known of all.
                    my %passes;
                    for my $key (@new) {
                        next unless $run{$key}[0] || $run{$key}[1] eq 'allowance_spent';
                        $run{$key} = [ 0, 'authority' ]
                            if grep { !( $passes{$_} //= $c->allows( $_, $asker ) ? 1 : 0 ) } Registry::Guard::slug_authority($key);
                    }
                    $memo->@{@new} = @run{@new};
                }
                return { map { $_ => $memo->{$_} } keys %asked };
            }
        );
        $self->helper(
            may_start_workflow => sub ( $c, $slug, $requester = undef ) {
                my $answer = $c->may_start_workflows( [$slug], $requester )->{ $slug // '' };
                return wantarray ? @$answer : $answer->[0];
            }
        );

        # The gate: may_start_workflow, rendering its refusal as each always has been. A background
        # workflow (Workflow->background: its job or endpoint starts its runs, never a person) is 404
        # for everyone, signed in or not, at its start, its steps and as a callcc target. An unknown or
        # closed workflow, or one whose pages' authority the requester lacks, is 403 Forbidden for
        # everyone; a role not admitted asks a signed-out visitor
        # to sign in (require_auth) and refuses anyone else 403; a disabled copy, a missing holding, and
        # a lapsed, spent or absent right answer 403 with the plan copy. Shared by the /:workflow routes
        # and by the callcc leg, which starts a run of a workflow the URL names in a different
        # placeholder. The public set stays open-ended without a list here: a workflow is reachable by
        # anyone because its YAML carries the public mark (session-checkout does; it creates the
        # visitor's account partway through, so even a login would be wrong). A request inside a run
        # already started (a step URL, or a GET resuming one) is not refused for the allowance its own
        # start spent; a lapse still refuses it. Returns true when the request may proceed.
        $self->helper(
            require_workflow_role => sub ( $c, $slug, %opt ) {
                my ( $ok, $why ) = $c->may_start_workflow($slug);
                return 1 if $ok || ( $opt{continuing} && $why eq 'allowance_spent' );
                if ( $why eq 'background' ) {
                    $c->reply->not_found;
                    return 0;
                }
                return $c->render_forbidden if $why eq 'unknown' || $why eq 'authority';
                if ( $why eq 'role' ) {
                    return 0 if $c->typed_text_back;
                    return 0 unless $c->require_auth;
                    return $c->render_forbidden;
                }
                $c->render_not_included;
                return 0;
            }
        );

        # The requester's home: the first of this tenant's homes for their role
        # (Workflow->homes_for_role, read from the request tenant's schema only) that
        # may_start_workflow admits, as a Workflow, or undef. A home's metadata only
        # claims a role; the gate decides, so configuration grants nothing. $requester
        # defaults to the signed-in user's (the requester helper); sign-in passes one
        # before it stashes anyone. Nobody signed in, or a requester for another
        # tenant, has no home.
        $self->helper(
            home_for => sub ( $c, $requester = undef ) {
                my $asker = $requester // $c->requester;
                return undef unless Registry::Guard::predicate('signed_in')->( undef, $asker );
                return undef unless ( $asker->{tenant} // '' ) eq ( $c->tenant // '' );
                require Registry::DAO::Workflow;
                my @homes = eval { Registry::DAO::Workflow->homes_for_role( $c->dao->db, $asker->{role} ) };
                $c->app->log->error("home lookup failed: $@") if $@;
                for my $home (@homes) {
                    return $home if $c->may_start_workflow( $home->slug, $requester );
                }
                return undef;
            }
        );

        # Where the requester's home is: /<slug>, or / when the home is the workflow
        # this tenant serves at / for them (storefront_workflow), and / with no home.
        $self->helper(
            home_url => sub ( $c, $requester = undef ) {
                my $home = $c->home_for($requester) // return '/';
                my $user = ( $requester // $c->requester )->{user};
                my $root = $c->app->storefront_workflow( $c->dao('registry')->db, $c->tenant,
                    started_by => $c->started_by($requester), user_id => ref $user ? $user->{id} : undef );
                return defined $root && $root eq $home->slug ? '/' : '/' . $home->slug;
            }
        );

        # The signed-in viewer's home menu as the shell shows it: the `menu` of their home's
        # (home_for) first step's metadata, read from this request's tenant on every request, keeping
        # only the entries whose slug may_start_workflow admits, in order, each { slug, label, group? }.
        # An entry that is not a mapping, names no plain slug, or has a label or group that is not text
        # is dropped, so a hand-edited row can neither grant nor inject. [] with no home.
        $self->helper(
            home_menu => sub ($c) {
                my $home = $c->home_for // return [];
                my $meta = eval { Registry::DAO::Workflow->home_of( $c->dao->db, $home->slug ) };
                $c->app->log->error("home menu lookup failed: $@") if $@;
                my $menu = ref $meta && ref $meta->{menu} eq 'ARRAY' ? $meta->{menu} : [];
                my $text = sub ($v) { defined $v && !ref $v && length $v };
                return [ grep {
                    ref $_ eq 'HASH'
                      && $text->( $_->{slug} ) && $_->{slug} =~ /\A[a-z0-9][a-z0-9_-]*\z/
                      && $text->( $_->{label} )
                      && ( !defined $_->{group} || $text->( $_->{group} ) )
                      && $c->may_start_workflow( $_->{slug} )
                } @$menu ];
            }
        );

        $self->hook(
            before_server_start => sub ( $server, @ ) {
                $self->import_schemas;
                $self->import_workflows(); # Use defaults: schema='registry', files=undef, verbose=0
                $self->setup_recurring_jobs;
            }
        );

        # A form that another site sends comes without our cookie (SameSite=Lax),
        # and never begins a session: its cookie would take the place of the one
        # the browser has, and sign its person out. Whatever the answer did,
        # nothing of a session is kept.
        $self->hook( after_dispatch => sub ($c) {
            return if uc( $c->req->method ) =~ /\A(?:GET|HEAD)\z/;
            my $origin = $c->req->headers->origin // return;
            return if ( Mojo::URL->new($origin)->host_port // '' ) eq ( $c->req->url->to_abs->host_port // '' );
            return if defined $c->signed_cookie( $c->app->sessions->cookie_name );
            delete @{ $c->stash }{qw( mojo.session mojo.active_session )};
        } );

        # A request of the editor's preview, whose every answer must be one that its frame can show.
        my $is_preview = sub ($c) { return uc $c->req->method eq 'POST' && $c->req->url->path->to_route =~ m{\A/page-editor/preview/?\z} };

        # CSRF token validation for all state-changing requests.
        # Webhook endpoints use their own HMAC-based auth and are excluded.
        # Accepts token from the csrf_token form field or the X-CSRF-Token header.
        $self->hook(
            before_dispatch => sub ($c) {
                my $method = uc $c->req->method;    # as the router takes it

                # Only validate state-changing HTTP methods
                return unless $method =~ /\A(?:POST|PUT|PATCH|DELETE)\z/;

                # An earlier hook (a refused bearer token) has answered already; rendering again dies.
                return if $c->stash('mojo.finished');

                # The logo path: its route accepts no state-changing request and refuses it without
                # reading the session, which checking a token here would read and write back.
                return if $c->stash('registry.sessionless');

                # Webhook endpoints use their own authentication scheme
                return if $c->req->url->path =~ m{^/webhooks/};

                # Dynamic client registration is anonymous: there is no session
                # to hold a token, and so are the token and revoke endpoints. Only these exact paths.
                return if $c->req->url->path->to_string =~ m{\A/oauth/(?:register|token|revoke)\z};

                # The MCP endpoint authenticates by bearer token alone, and refuses anything else itself.
                return if $c->req->url->path->to_string eq '/mcp';

                # Bearer-token-authenticated requests use key-based auth, not sessions
                my $cu = $c->stash('current_user');
                return if $cu && $cu->{api_key};

                # WebAuthn endpoints have built-in origin validation via the protocol
                return if $c->req->url->path =~ m{^/auth/webauthn/};

                # Sign out, on a page that was open until its session ended: there
                # is nothing to protect any more, and the person gets what they want.
                return if $c->req->url->path->to_route eq '/auth/logout' && !$c->session('user_id');

                # Minion's dashboard is Minion's own app, and Minion checks the
                # CSRF token on its job and schedule changes itself. Here its
                # requests are held to the other standard defence too: they must
                # come from this app's own origin, by Origin or else Referer, or
                # carry a token. A tokenless request with neither is refused, as
                # a tokenless cross-site one is.
                return if $c->req->url->path =~ m{^/platform/jobs/} && $c->is_from_here;

                my $supplied =
                     $c->req->param('csrf_token')
                  || $c->req->headers->header('X-CSRF-Token')
                  || '';

                # A form that another site sends comes without our cookie. No
                # token is made for it: that would begin a new session, whose
                # cookie takes the place of the one the browser has, and so
                # signs its person out.
                my $held = $c->session->{csrf_token};

                # Mojolicious masks each issued token afresh (BREACH), so
                # compare through its own unmasking check, never with eq.
                my $check = defined $held && $c->app->validator->validation
                    ->csrf_token($held)
                    ->input( { csrf_token => $supplied } )
                    ->csrf_protect;

                if ( !$check || $check->has_error('csrf_token') ) {
                    return Registry::Controller::PagePreview->refuse($c) if $c->$is_preview && $c->is_from_here;
                    return if $c->typed_text_back;
                    $c->render_session_ended;
                    $c->stash( exception => 'CSRF' );
                }
            }
        );

        # Set security headers on every response
        # Build CSP with optional static asset origin. Scripts come from files
        # only: a script or event attribute written into a page does not run.
        my $static_origin = $static_url ? " $static_url" : '';
        my $csp = join( '; ',
            "default-src 'self'$static_origin",
            "script-src 'self' js.stripe.com$static_origin",
            "style-src 'self' 'unsafe-inline' fonts.googleapis.com$static_origin",
            "connect-src 'self' api.stripe.com",
            "frame-src js.stripe.com",
            "img-src 'self' data:$static_origin",
            "font-src 'self' fonts.googleapis.com fonts.gstatic.com$static_origin",
            "object-src 'none'",
            "base-uri 'none'",
        );
        # The page editor holds a frame of this site's (registry.frame is around), and the preview is shown
        # in it (inside): as an origin of its own, where no script runs and no form is sent.
        my %csp_of = ( '' => $csp, around => $csp =~ s/frame-src \K/'self' /r, inside => "sandbox; $csp" );
        $self->hook(
            after_dispatch => sub ($c) {
                my $headers = $c->res->headers;
                my $frame   = $c->stash('registry.frame') // ( $c->$is_preview ? 'inside' : '' );
                $headers->header( 'X-Frame-Options'        => $frame eq 'inside' ? 'SAMEORIGIN' : 'DENY' );
                $headers->cache_control('no-store') if $frame eq 'inside';
                $headers->header( 'X-Content-Type-Options' => 'nosniff' );
                $headers->header( 'X-XSS-Protection'       => '0' );
                # A route may set a stricter policy of its own (the logo does); it is kept, never joined.
                $headers->header( 'Content-Security-Policy' => $csp_of{$frame} )
                    unless defined $headers->header('Content-Security-Policy');

                # The URL of the page is itself a secret on two routes:
                # /auth/magic/:token and /auth/verify-email/:token carry a
                # credential in the path, and every page in this layout pulls a
                # stylesheet from fonts.googleapis.com. Modern browsers default
                # to strict-origin-when-cross-origin and would send only the
                # origin, so this asserts the behaviour rather than inheriting
                # it -- an older browser, or a future one with a looser default,
                # would otherwise hand a live magic-link URL to a third party in
                # a Referer header. #450.
                $headers->header(
                    'Referrer-Policy' => 'strict-origin-when-cross-origin' );

                # HSTS only over HTTPS (direct TLS or via trusted proxy)
                my $forwarded_proto = $c->req->headers->header('X-Forwarded-Proto') // '';
                if ( $c->req->is_secure || $forwarded_proto eq 'https' ) {
                    $headers->header(
                        'Strict-Transport-Security' => 'max-age=31536000; includeSubDomains'
                    );
                }
            }
        );

        # Inject the CSRF hidden input into every HTML form in the rendered response.
        # This covers all templates without requiring each one to be updated individually.
        # The token value comes from the session-bound csrf_token helper.
        $self->hook(
            after_render => sub ($c, $output, $format) {
                return unless $format && $format eq 'html';
                return unless ref $output eq 'SCALAR';
                return if $c->stash('registry.sessionless');

                # A token begins a session, so only a form is a reason for one.
                return unless $$output =~ /<form\b/i;

                my $token = $c->csrf_token;
                my $hidden = qq{<input type="hidden" name="csrf_token" value="$token">};

                # Insert the hidden field immediately after each opening <form tag
                $$output =~ s{(<form\b[^>]*>)}{$1$hidden}gi;
            }
        );

        # Rate limiting: wraps dispatch, so a limited request stops at its 429
        # before any before_dispatch hook (auth, CSRF, redirects) or route runs.
        # Webhooks and the asset paths public/ is served at are excluded (see
        # Registry::Middleware::RateLimit). Auth endpoints (login, signup, etc.)
        # are limited to 10 req/min per IP; anonymous requests to 100 req/min per IP.
        # A request carrying a credential is not counted up front: it passes the
        # auth hook first, and the before_dispatch below, registered after it,
        # counts it against its person (300 req/min), or its address if unknown.
        my $rate_limiter = Registry::Middleware::RateLimit->new;
        $self->helper( rate_limiter => sub ($c) { $rate_limiter } );
        $self->hook(
            around_dispatch => sub ($next, $c) {
                $rate_limiter->around_dispatch($next, $c);
            }
        );
        $self->hook( before_dispatch => sub ($c) { $rate_limiter->limited_after_auth($c) } );

        # Canonical domain redirect: if the tenant has a canonical domain and the
        # request arrived on a different host, redirect with 301. The per-request
        # DB query is an accepted trade-off (see spec); the index keeps it fast.
        $self->hook(
            before_dispatch => sub ($c) {
                # Something earlier has answered (a post-auth 429); a redirect must not replace it.
                return if $c->stash('mojo.finished');

                my $path = $c->req->url->path;

                # Skip webhook, health check, and static asset paths
                return if $path =~ m{^/(webhooks|health|assets)};

                # A connector client follows its metadata, which names the
                # canonical host already, and never follows a redirect.
                return if is_connector_path( $path->to_route );

                my $host = lc($c->req->url->to_abs->host // '');
                return unless $host;

                # Resolve tenant and check for canonical domain
                # The platform tenant included: with a canonical_domain set it
                # is redirected like any tenant, and without one it is not.
                my $tenant_slug = $c->tenant;

                try {
                    # Look up the tenant record in the registry schema (tenants table lives there)
                    my $dao = $c->dao('registry');
                    my $tenant = Registry::DAO::Tenant->find($dao->db, { slug => $tenant_slug });
                    return unless $tenant && $tenant->canonical_domain;

                    my $canonical = lc($tenant->canonical_domain);

                    # Skip if already on the canonical domain (prevents redirect loops)
                    return if $host eq $canonical;

                    # Build redirect URL preserving path and query
                    my $redirect = $c->req->url->to_abs->clone;
                    $redirect->host($canonical);
                    $c->res->headers->location($redirect->to_string);
                    $c->rendered(301);
                }
                catch ($e) {
                    $c->app->log->warn("Canonical domain redirect failed: $e");
                }
            }
        );

        # Legacy school route removed -- storefront at / replaces it

        # Health check / readiness probe endpoint (no auth required).
        # Performs a trivial SELECT 1 against the registry DB so that the probe
        # reflects actual database reachability, not just process liveness.
        # Returns HTTP 200 on success, HTTP 503 when the DB is unavailable.
        $self->routes->get('/health')->to(cb => sub ($c) {
            my $ts = time();
            eval {
                $c->dao('registry')->db->query('SELECT 1');
            };
            if ($@) {
                my $err = $@;
                $c->app->log->error("Health check DB probe failed: $err");
                $c->render(
                    json   => { status => 'error', db => 'down', timestamp => $ts },
                    status => 503,
                );
                return;
            }
            $c->render(json => { status => 'ok', db => 'ok', timestamp => $ts });
        })->name('health_check');

        # The platform's terms, anonymous on the apex and every tenant host.
        $self->routes->get('/terms')->to( cb => sub ($c) {
            $c->render( 'terms', terms_version => Registry::Terms::VERSION );
        } )->name('terms');

        # A tenant's logo by content hash, public on every host (Registry::Controller::Brand). Every
        # method and name under the path comes here, so none falls through to the workflow catch-all.
        $self->routes->any('/brand/logo/*file')->to('brand#logo')->name('brand_logo');

        # Webhook routes (no auth required)
        $self->routes->post('/webhooks/stripe')->to('webhooks#stripe')
          ->name('webhook_stripe');
        $self->routes->post('/webhooks/stripe/connect')->to('webhooks#stripe_connect')
          ->name('webhook_stripe_connect');

        # Root route dispatches to whichever storefront belongs to the
        # requester -- see storefront_workflow. It deliberately names no
        # workflow: a static one here is what made the apex serve a tenant's.
        $self->routes->get('/')->to('workflows#index')->name('root_handler');
        $self->routes->post('/')->to('workflows#start_workflow');

        my $r = $self->routes;

        # Teacher routes: staff and admin. The teacher page is the viewer's home now
        # (admin-dashboard's today's events link each register), so its old paths
        # send them there: to their resolved home, which a tenant may configure.
        my $teacher = $r->under('/teacher')->to( cb => guarded('admin_or_staff') );
        $teacher->get( '/' => sub ($c) { $c->redirect_to( $c->home_url ) } )->name('teacher_dashboard');
        $teacher->get( '/dashboard' => sub ($c) { $c->redirect_to( $c->home_url ) } );
        $teacher->get('/attendance/:event_id')->to('teacher_dashboard#attendance')->name('teacher_attendance');
        $teacher->post('/attendance/:event_id')->to('teacher_dashboard#mark_attendance')->name('teacher_mark_attendance');

        # The family's panels, which the family home (the storefront at /) embeds.
        # The dashboard page itself is the viewer's home now, so it redirects there.
        # Must be declared before workflow routes to avoid conflicts
        my $parent = $r->under('/parent')->to( cb => guarded('family_or_staff') );
        $parent->get( '/dashboard' => sub ($c) { $c->redirect_to( $c->home_url ) } )->name('parent_dashboard');
        # A family's own bookings and messages: a parent's or a student's alone.
        $parent->under('/dashboard/bookings')->to( cb => guarded('family') )
          ->get('/')->to('parent_dashboard#bookings')->name('parent_dashboard_bookings');
        $parent->under('/dashboard/messages')->to( cb => guarded('family') )
          ->get('/')->to('parent_dashboard#messages')->name('parent_dashboard_messages');
        $parent->get('/dashboard/upcoming_events')->to('parent_dashboard#upcoming_events')->name('parent_dashboard_upcoming_events');
        $parent->get('/dashboard/recent_attendance')->to('parent_dashboard#recent_attendance')->name('parent_dashboard_recent_attendance');
        $parent->get('/dashboard/unread_messages_count')->to('parent_dashboard#unread_messages_count')->name('parent_dashboard_unread_messages_count');

        # Admin Dashboard routes: requires admin or staff role
        # Must be declared before workflow routes to avoid conflicts
        my $admin = $r->under('/admin')->to( cb => guarded('admin_or_staff') );
        # The admin and staff home is admin-dashboard's page; its old address goes there. A fixed
        # same-host path: nothing in the request chooses where this goes.
        $admin->get( '/dashboard' => sub ($c) { $c->redirect_to('/admin-dashboard') } )->name('admin_dashboard');
        $admin->get('/dashboard/program_overview')->to('admin_dashboard#program_overview')->name('admin_dashboard_program_overview');
        $admin->get('/dashboard/todays_events')->to('admin_dashboard#todays_events')->name('admin_dashboard_todays_events');
        $admin->get('/dashboard/waitlist_management')->to('admin_dashboard#waitlist_management')->name('admin_dashboard_waitlist_management');
        $admin->get('/dashboard/recent_notifications')->to('admin_dashboard#recent_notifications')->name('admin_dashboard_recent_notifications');
        $admin->get('/dashboard/outstanding_instalments')->to('admin_dashboard#outstanding_instalments')->name('admin_dashboard_outstanding_instalments');
        $admin->get('/dashboard/enrollment_trends')->to('admin_dashboard#enrollment_trends')->name('admin_dashboard_enrollment_trends');
        $admin->get('/dashboard/export')->to('admin_dashboard#export_data')->name('admin_dashboard_export');
        $admin->post('/dashboard/send_bulk_message')->to('admin_dashboard#send_bulk_message')->name('admin_dashboard_send_bulk_message');
        $admin->get('/dashboard/pending_requests')->to('admin_dashboard#pending_requests')->name('admin_dashboard_pending_requests');
        $admin->get('/dashboard/messages')->to('admin_dashboard#messages')->name('admin_dashboard_messages');

        # Offboarding. A departed staff member has to lose access without losing
        # the history that points at them -- events.teacher_id and
        # entitlement_uses.recorded_by are references to their row.
        # The people page is user-creation's landing page. A fixed same-host
        # path: nothing in the request chooses where this goes.
        $admin->get('/people' => sub ($c) { $c->redirect_to('/user-creation') })->name('admin_people');
        $admin->get('/connections')->to('connections#index')->name('admin_connections');
        $admin->post('/connections/:grant_id/revoke')->to('connections#revoke')->name('admin_connections_revoke');
        $admin->post('/people/:id/deactivate')->to('people#deactivate')->name('admin_people_deactivate');
        $admin->post('/people/:id/reactivate')->to('people#reactivate')->name('admin_people_reactivate');
        $admin->post('/people/:id/invite')->to('people#invite')->name('admin_people_invite');
        # #424: user_type could be set at creation and never again. The privilege
        # rule lives in the DAO, because this group is open to staff as well as
        # admin and a guard only in the template is not a guard.
        $admin->post('/people/:id/role')->to('people#role')->name('admin_people_role');

        # Publish / unpublish programs and sessions.
        $admin->post('/programs/:id/status')
            ->to('admin_dashboard#set_program_status')
            ->name('admin_program_status');
        $admin->post('/sessions/:id/status')
            ->to('admin_dashboard#set_session_status')
            ->name('admin_session_status');
        # #419: capacity, the waitlist toggle and the price were all written
        # once by GenerateEvents and could never be changed. The publish toggle
        # was the only session route in the application.
        $admin->get('/sessions/:id/edit')
            ->to('admin_dashboard#edit_session')
            ->name('admin_session_edit');
        $admin->post('/sessions/:id/settings')
            ->to('admin_dashboard#update_session')
            ->name('admin_session_settings');

        # The platform tenant's own admin screens' routes: the redirects to its
        # page workflows and the POSTs those pages make.
        #
        # Under its own `under` rather than $admin_only: that group asks
        # require_role('admin'), which Morgan satisfies -- and these are the
        # platform's screens, not a tenant admin's to read.
        my $platform = $r->under('/platform')->to( cb => guarded('platform_admin') );
        $platform->get('/')->to( cb => sub ($c) {
            $c->redirect_to('/platform-tenants');
        } )->name('platform_index');

        # The surfaces that cross tenants, behind the operator right rather
        # than platform-admin-ness: a sibling `under` on the same prefix, not
        # one nested inside $platform, because the right belongs to whichever
        # tenant holds it and its admins need not be the platform's.
        my $operator = $r->under('/platform')->to( cb => guarded('operator') );

        # Minion's own dashboard. #426's first step, and the cheapest: the job
        # queue is the answer to "is the automation running" and it was
        # answerable only through psql or `registry minion job`. Mounting what
        # Minion already ships retires more terminal work than anything else on
        # that list.
        #
        # route => the mount point, so links inside the dashboard stay under it.
        $self->plugin( 'Minion::Admin' => { route => $operator->any('/jobs') } );

        # The platform's screens are page workflows (workflows/platform-*.yml):
        # the fleet (#426 step 2), revenue (step 3), usage, the runbook (step 4)
        # and settings. Each old GET answers a fixed same-host 302 to its page,
        # behind the guard it always had; the POSTs below stay routes.
        for my $page (qw( tenants runbook settings )) {
            $platform->get( "/$page" => sub ($c) { $c->redirect_to("/platform-$page") } )->name("platform_$page");
        }
        for my $page (qw( revenue usage )) {
            $operator->get( "/$page" => sub ($c) { $c->redirect_to("/platform-$page") } )->name("platform_$page");
        }

        # A kept POST that refuses its input answers 400 on its page: the page
        # workflow's landing template, with its step's landing_data and the error.
        my $platform_page = sub ( $c, $slug, $class, %extra ) {
            my $data = $class->landing_data( $c->dao->db, {}, requester => $c->requester, log => $c->app->log );
            return $c->render_forbidden if $data isa Registry::Refusal;
            $c->render( template => "$slug/index", workflow => $slug, status => 400, %$data, %extra );
        };

        # The operator changes a resource limit's units, e.g. studios per day.
        # A refused value answers on the page with the DAO's own message.
        $operator->post('/usage/limits/:resource_id/:meter_key')->to( cb => sub ($c) {
            require Registry::DAO::Resource;
            require Registry::DAO::WorkflowSteps::PlatformUsage;
            my $db = $c->dao->db;
            my $ok = eval {
                Registry::DAO::Resource->set_limit_units( $db, $c->stash('resource_id'), $c->stash('meter_key'), scalar $c->param('units') );
                1;
            };
            return $c->redirect_to('/platform-usage') if $ok;
            my $error = $@ =~ s/ at \S+ line \d+\.?\s*\z//sr;
            # Only the DAO's own messages reach the page; anything else is not ours to show.
            $c->$platform_page( 'platform-usage', 'Registry::DAO::WorkflowSteps::PlatformUsage',
                error => $error =~ /\A(?:units must|no such resource|no limit on )/ ? $error : 'That limit could not be changed.' );
        } )->name('platform_usage_limit');

        # `registry platform set` and `unset` as one screen action: `unset=1`
        # returns the key to NULL, otherwise `value` is stored. The acting
        # user is passed as the actor, so updated_by records who changed it.
        $platform->post('/settings/:key')->to( cb => sub ($c) {
            require Registry::DAO::PlatformSetting;
            require Registry::DAO::WorkflowSteps::PlatformSettings;
            my $user  = $c->stash('current_user');
            my $key   = $c->stash('key');
            my $value = $c->param('unset') ? undef : $c->param('value');

            # As the CLI does: a blank is refused rather than stored, since
            # stored it reads as "set to nothing"; an unknown key is refused
            # by name. Both answer on the screen, with what exists beside it.
            my $error;
            if ( !$c->param('unset') && ( $value // '' ) !~ /\S/ ) {
                $error = "'$key' needs a value; use Unset to return it to its default";
            }
            else {
                eval {
                    Registry::DAO::PlatformSetting->set( $c->dao->db, $key, $value, $user->{id} );
                    1;
                } or $error = $@ =~ s/ at \S+ line \d+\.?\s*\z//r;
            }

            return $c->redirect_to('/platform-settings') unless $error;
            $c->$platform_page( 'platform-settings', 'Registry::DAO::WorkflowSteps::PlatformSettings', error => $error );
        } )->name('platform_settings_update');

        # Domain management routes: admin-only (staff cannot access)
        # This is a separate under() group from $admin so that staff cannot reach
        # these routes even though staff can reach other /admin/* routes.
        my $admin_only = $r->under('/admin')->to( cb => guarded('admin') );
        # Stripe Connect onboarding: admin-only, like domains. It decides where
        # the money lands and it is the tenant's own Stripe identity, so staff
        # who can otherwise reach /admin/* do not get to start or change it.
        # The payments page is offer-publishing's landing page. A fixed
        # same-host path: nothing in the request chooses where this goes.
        $admin_only->get('/billing' => sub ($c) { $c->redirect_to('/offer-publishing') })->name('admin_billing');
        $admin_only->post('/billing/connect')->to('StripeConnect#start')->name('admin_billing_connect');
        $admin_only->get('/billing/refresh')->to('StripeConnect#refresh')->name('admin_billing_refresh');
        $admin_only->get('/billing/return')->to('StripeConnect#finish')->name('admin_billing_return');

        $admin_only->post('/people/:id/finances')->to('People#finances')->name('admin_people_finances');

        $admin_only->get('/domains')->to('TenantDomains#index')->name('admin_domains');
        $admin_only->post('/domains')->to('TenantDomains#add')->name('admin_domains_add');
        $admin_only->post('/domains/:id/verify')->to('TenantDomains#verify')->name('admin_domains_verify');
        $admin_only->post('/domains/:id/primary')->to('TenantDomains#set_primary')->name('admin_domains_primary');
        $admin_only->post('/domains/:id/remove')->to('TenantDomains#remove')->name('admin_domains_remove');

        # The tenant's brand: display name, accent and logo (ADR 008 amendment keeps it a route).
        $admin_only->get('/brand')->to('Brand#edit')->name('admin_brand');
        $admin_only->post('/brand')->to('Brand#save')->name('admin_brand_save');

        # Whom the tenant's messages reach: the people paying, the attendees or both.
        $admin_only->get('/messaging')->to('MessageSettings#edit')->name('admin_messaging');
        $admin_only->post('/messaging')->to('MessageSettings#save')->name('admin_messaging_save');

        # Auth routes (unprotected -- no require_auth)
        my $auth = $r->under('/auth');
        $auth->get('/login')->to('Auth#login');
        $auth->get('/magic-link-sent')->to('Auth#magic_link_sent');
        $auth->post('/magic/request')->to('Auth#request_magic_link');
        $auth->post('/magic/code')->to('Auth#sign_in_with_code');
        $auth->get('/magic/:token')->to('Auth#verify_magic_link');
        $auth->post('/magic/:token/complete')->to('Auth#complete_magic_link');
        $auth->post('/logout')->to('Auth#logout');
        $auth->get('/verify-email/:token')->to('Auth#verify_email');
        $auth->get('/register-passkey')->to('Auth#register_passkey');
        $auth->post('/webauthn/register/begin')->to('Auth#webauthn_register_begin');
        $auth->post('/webauthn/register/complete')->to('Auth#webauthn_register_complete');
        $auth->post('/webauthn/auth/begin')->to('Auth#webauthn_auth_begin');
        $auth->post('/webauthn/auth/complete')->to('Auth#webauthn_auth_complete');
        $auth->post('/api-keys')->to('Auth#create_api_key');
        $auth->get('/api-keys')->to('Auth#list_api_keys');

        # The Claude connector: metadata documents and dynamic registration
        $r->get('/.well-known/oauth-protected-resource')->to('OAuth#protected_resource');
        $r->get('/.well-known/oauth-protected-resource/mcp')->to('OAuth#protected_resource');
        $r->get('/.well-known/oauth-authorization-server')->to('OAuth#authorization_server');
        $r->any('/mcp')->to('connector#serve');
        $r->post('/oauth/register')->to('OAuth#register');
        $r->post('/oauth/token')->to('OAuth#token');
        $r->post('/oauth/revoke')->to('OAuth#revoke');
        $r->get('/oauth/authorize')->to('OAuth#authorize');
        $r->post('/oauth/authorize')->to('OAuth#decide');

        # Location routes
        $r->get('/locations/:slug')->to('locations#show')
          ->name('show_location');

        # Outcome definition routes
        $r->get('/outcome/definition/:id')->to('workflows#get_outcome_definition')->name('outcome.definition');
        $r->post('/outcome/validate')->to('workflows#validate_outcome')->name('outcome.validate');

        # Tenant signup validation routes
        $r->post('/tenant-signup/validate-subdomain')->to('workflows#validate_subdomain')->name('tenant_signup.validate_subdomain');

        # Message routes -- must be declared before the /:workflow catch-all.
        # The guard admits the roles the controller serves at all; each action
        # still checks which of them it serves.
        my $messages = $r->under('/messages')->to( cb => guarded('message_center') );
        $messages->get('/')->to('messages#index')->name('messages_index');
        $messages->post('/')->to('messages#create')->name('messages_create');
        $messages->get('/preview_recipients')->to('messages#preview_recipients')->name('messages_preview_recipients');
        $messages->get('/unread_count')->to('messages#unread_count')->name('messages_unread_count');
        $messages->get('/:id')->to('messages#show')->name('messages_show');
        $messages->post('/:id/mark_read')->to('messages#mark_read')->name('messages_mark_read');
        $messages->post('/:id/cancel')->to('messages#cancel')->name('messages_cancel');

        # Waitlist routes -- must be declared before the /:workflow catch-all
        # /waitlist/status must be declared before /waitlist/:id, or the literal
        # is captured as an :id and cast to a uuid.
        # Any signed-in user's own entries, as the controller serves them.
        $r->under('/waitlist/status')->to( cb => guarded('signed_in') )
          ->get('/')->to('waitlist#parent_status')->name('waitlist_status');
        $r->get('/waitlist/:id')->to('waitlist#show')->name('waitlist_show');
        $r->post('/waitlist/:id/accept')->to('waitlist#accept')->name('waitlist_accept');
        $r->post('/waitlist/:id/decline')->to('waitlist#decline')->name('waitlist_decline');

        # The page editor's preview, no step of its workflow: it stores nothing and needs no run.
        $r->post('/page-editor/preview')->to('page_preview#show')->name('page_preview');

        # Workflow routes -- catch-all, must be declared last among /:path routes.
        # Nothing stood between a workflow slug and an anonymous visitor here:
        # the controller checks no role of its own, so every admin surface was
        # reachable by anyone who knew its slug. The guard is per-slug rather
        # than blanket because the acquisition funnels live under this same
        # catch-all -- see require_workflow_role.
        my $UUID = qr/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/;
        # Routes hang off $start or $in_run, never directly off $w, or they skip the can_run gate.
        my $w = $r->under("/:workflow")->to( 'workflows#',
            cb => sub ($c) {
                # An unknown slug is a 404 before anything dereferences the
                # workflow it did not find. This is the most public surface in
                # the app and the catch-all for every unmatched path, so what
                # arrives here is mostly crawlers: answering 500 says "this
                # broke" where the truth is "that does not exist", and buries
                # real failures in the one log an operator reads. #431.
                # Resolved here rather than through Workflows::workflow():
                # inside an under callback $c is a plain
                # Mojolicious::Controller, so the controller's own method is
                # not available -- asking for it is itself a 500.
                my $slug = $c->stash('workflow');

                # Serveable: a row in this schema or a legacy `{slug}/index`
                # template. Only a slug with neither is a 404; a template with
                # no row here (tenant-signup on a TENANT host, whose row lives
                # only in registry) is known, and require_workflow_role below
                # refuses it 403, because the gate never falls back to
                # registry's row.
                my $serveable = $slug
                  && ( $c->dao->find( 'Registry::DAO::Workflow', { slug => $slug } )
                    || $c->app->renderer->template_path({
                           template => "$slug/index",
                           format   => 'html',
                           handler  => 'ep',
                       }) );

                unless ($serveable) {
                    # Rendered AND false: an under callback that returns true
                    # lets dispatch carry on into the action, which is how this
                    # first attempt still reached
                    # _find_or_create_run's `$workflow->slug` -- the second
                    # undefended dereference #431 names.
                    $c->reply->not_found;
                    return 0;
                }

                return 1;
            } );

        # The gate itself is per route shape. A start (or a visit that may start one) is held to everything;
        # a step of a run, which the route captures as :run, was admitted when it started and is not refused
        # for the allowance that start spent, only for a lapse or a disabled copy.
        my $start = $w->under('')->to(
            cb => sub ($c) { $c->require_workflow_role( $c->stash('workflow'), continuing => $c->resumes_run( $c->stash('workflow') ) ) } );
        $start->get('')->to('#index')->name("workflow_index");
        $start->post('')->to('#start_workflow')->name("workflow_start");

        # A run id is a uuid, so a path segment that cannot be one does not name
        # a run and never reaches a query. Production was taking four of these
        # an hour from crawler traffic on /<workflow>/session/<step>, where
        # 'session' hit the uuid cast inside the SELECT and raised
        # `invalid input syntax for type uuid` -- a database error in the log,
        # indistinguishable at a glance from a real one. Constrained here rather
        # than guarded in the controller because a route that does not match is
        # a 404 with no code at all. #431.
        my $in_run = $w->under( '/:run' => [ run => $UUID ] )->to(
            cb => sub ($c) { $c->require_workflow_role( $c->stash('workflow'), continuing => 1 ) } );
        $in_run->get('/:step')->to('#get_workflow_run_step')->name("workflow_step");
        $in_run->post('/:step')->to('#process_workflow_run_step')->name("workflow_process_step");
        $in_run->post('/callcc/:target')->to('#start_continuation')->name("workflow_callcc");

    }

    # The tenant an authenticated user is permitted to act as, or undef.
    # A member may act as their own tenant. Acting as any other is the operator
    # right (spec, "Decided with perigrin"): an admin-role member of a tenant
    # that holds `operator`, asked of the one read seam -- never the platform's
    # slug or id. Either way the tenant must exist.
    method _acting_tenant_for ($c, $requested) {
        return undef unless defined $requested && length $requested;
        # Same shape the caller enforces; checked here too so a malformed value
        # never reaches the query.
        return undef unless $requested =~ /\A[a-z][a-z0-9_]{0,62}\z/;

        my $user_id = $c->session('user_id')
          || ( $c->stash('current_user') // {} )->{id};
        return undef unless $user_id;

        my $permitted = eval {
            require Registry::DAO::Tenant;
            my $db = $c->dao('registry')->db;
            my $tenant_id = $db->query(
                'SELECT id FROM registry.tenants WHERE slug = ?', $requested )->array;
            $tenant_id
              && ( $db->query( 'SELECT 1 FROM registry.tenant_users WHERE user_id = ? AND tenant_id = ?',
                       $user_id, $tenant_id->[0] )->rows
                || Registry::DAO::Tenant->admin_of_holder( $db, $user_id, 'operator' ) );
        };
        if ($@) {
            $c->app->log->warn("Tenant membership check failed: $@");
            return undef;
        }
        return $permitted ? $requested : undef;
    }

    # The slug of the storefront $tenant serves (Workflow->storefront, which %runner is for: the gate passes
    # the signed-in person), or undef. $db is any handle: the tenant's rows are read through its own schema.
    method storefront_workflow ( $db, $tenant, %runner ) {
        require Registry::DAO::Tenant;
        require Registry::DAO::Workflow;
        my $holder = Registry::DAO::Tenant->find( $db, { slug => $tenant } ) or return undef;
        return Registry::DAO::Workflow->storefront( $self->dao($tenant)->db, $holder, %runner );
    }

    method import_workflows ($schema = 'registry', $files = undef, $verbose = 0) {
        # If no files specified, find all workflow YAML files
        my @workflow_files;
        if ($files && @$files) {
            @workflow_files = @$files;
        } else {
            @workflow_files = $self->home->child('workflows')->list_tree->grep(qr/\.ya?ml$/)->each;
        }

        # Delegate to DAO helper method for consistent logic
        my $dao = $self->dao($schema);
        my $output = $dao->import_workflows(\@workflow_files, $verbose);

        # Log output if not verbose (verbose mode outputs directly)
        if (!$verbose && $output) {
            for my $line (split /\n/, $output) {
                $self->log->debug($line) if $line;
            }
        }
    }

    method import_schemas () {
        # Delegate to Registry::Command::schema for consistent logic
        my $schema_cmd = Registry::Command::schema->new(app => $self);

        # Capture output and log it instead of printing to stdout
        my $output = '';
        {
            local *STDOUT;
            open STDOUT, '>', \$output;
            $schema_cmd->load('registry');
        }

        # Log each imported schema
        for my $line (split /\n/, $output) {
            $self->log->debug($line) if $line;
        }
    }

    # Seeds each sweep's chain; from then on every run queues its own next
    # run (Registry::Job::Recurring), so a sweep recurs between deploys.
    method setup_recurring_jobs {
        for my $task ( Registry::Job::Recurring->tasks ) {
            Registry::Job::Recurring->enqueue_next( $self, $task )
                and $self->log->info("Scheduled recurring $task job");
        }
    }

    # Platform base domains under which wildcard tenant subdomains are served.
    # Defaults to the platform's own domains so production works with no extra
    # configuration; REGISTRY_BASE_DOMAINS (comma-separated) overrides the default
    # for other environments (e.g. staging). The list lets us tell a tenant
    # subdomain (<slug>.<base>) from the platform apex (<base> itself) and from
    # custom domains (under no base) -- without it the apex domain's own label is
    # wrongly taken as a tenant slug. 'localhost' is included so the test
    # convention <slug>.localhost keeps working.
    method _base_domains {
        return Registry::Utility::BaseDomain::base_domains();
    }

    # The tenant the request's host names, as ( $slug, $source ). $slug is undef
    # when it names none. $source says how it was worked out:
    #   subdomain   <slug>.<base domain>
    #   domain      a verified custom domain
    #   none        the platform's own address, or a host nobody has claimed
    #   unverified  a custom domain some tenant added and has not verified
    #   unknown     the custom domain lookup failed
    method _host_tenant ($c) {
        my $host = lc( $c->req->headers->host // '' ) =~ s/:\d+\z//r =~ s/\.\z//r;
        return ( undef, 'none' ) unless length $host;

        # The platform's own domains come before any lookup: a row naming one of
        # them, whoever owns it, must not take the platform's address away.
        my @bases = $self->_base_domains;
        return ( undef, 'none' ) if grep { $host eq $_ || $host eq "www.$_" } @bases;

        # A tenant subdomain is exactly one label under a base domain.
        for my $base (@bases) {
            return ( $1, 'subdomain' ) if $host =~ /\A([^.]+)\.\Q$base\E\z/;
        }

        try {
            require Registry::DAO::TenantDomain;
            # Held while its handle is in use: the handle dies with its DAO.
            my $registry_dao = $c->dao('registry');
            my $db           = $registry_dao->db;
            my $domain = Registry::DAO::TenantDomain->find_by_domain( $db, $host )
                or return ( undef, 'none' );
            my $slug = Registry::DAO::Tenant->find( $db, { id => $domain->tenant_id } )->slug;
            return ( $slug, 'domain' ) if $domain->status eq 'verified';
            return ( undef, $slug eq 'registry' ? 'none' : 'unverified' );
        }
        catch ($e) {
            $c->app->log->warn("Custom domain lookup failed: $e");
            return ( undef, 'unknown' );
        }
    }
}

__END__

=pod

=encoding utf-8

=head1 NAME

Registry - Registration software for events

=head1 DESCRIPTION

This is a simple registration system for events. It is designed to be

=head1 AUTHOR

Chris Prather <chris.prather@tamarou.com>

=head1 COPYRIGHT AND LICENSE

This software is copyright (c) 2024 by Tamarou LLC.

This is free software; you can redistribute it and/or modify it under
the same terms as the Perl 5 programming language system itself.
