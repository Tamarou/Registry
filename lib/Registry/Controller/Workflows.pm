use 5.42.0;
use utf8;
use Object::Pad;

class Registry::Controller::Workflows :isa(Registry::Controller) {
    use Carp qw(confess);
    use DateTime;
    use Mojo::Promise ();
    use Registry::FormNote;
    use Registry::Refusal;
    use Registry::Job::ContinueWorkflowRun;
    use Registry::Utility::BaseDomain ();

    method workflow ( $slug = $self->param('workflow') ) {
        my $dao = $self->dao;
        return $dao->find( Workflow => { slug => $slug } );
    }

    # A run named in the URL, only if it belongs to the URL's workflow. The
    # gate checks the slug, so a run of any other workflow -- admin-only, or one
    # with no roles -- would otherwise be reachable through a public slug.
    # undef either way, so callers answer 404 without confirming the run exists.
    method run ( $id = $self->param('run') ) {
        my $workflow = $self->workflow or return undef;
        my ($run) = $self->dao->find( WorkflowRun => { id => $id, workflow_id => $workflow->id } );
        return $run && $self->_may_act_on($run) ? $run : undef;
    }

    # A run answers only to whoever started it. Once it names a user -- the
    # signed-in starter, or the account it created or was seeded for partway --
    # only that user; before then, only the browser session that started it.
    # Everyone else gets the same undef as an unknown run, before anything is
    # written to it.
    method _may_act_on ($run) {
        my $data   = $run->data // {};
        my @owners = grep { defined && length }
          $data->{user_id}, ( ref $data->{user} eq 'HASH' ? $data->{user}{id} : () );

        if (@owners) {
            my $current_user = $self->stash('current_user');
            my $me = ref $current_user ? $current_user->{id} : undef;
            return 0 unless defined $me;
            return !grep { $_ ne $me } @owners;
        }

        return !!grep { $_ eq $run->id } @{ $self->session->{workflow_runs} // [] };
    }

    # shortcut: the session cookie keeps only the latest 20 unowned runs; a
    # visitor juggling more loses the oldest. Move to a server-side table if that bites.
    method _bind_to_session ($run) {
        my @runs = ( ( grep { $_ ne $run->id } @{ $self->session->{workflow_runs} // [] } ), $run->id );
        splice @runs, 0, @runs - 20 if @runs > 20;
        $self->session->{workflow_runs} = \@runs;
    }

    # Who this request's run is for the meter and can_run: the app's started_by, from the session alone.
    method _started_by () { $self->started_by }

    # The signed-in person whose own right may admit the run; not the user_id column, which is a key into
    # this schema's users (see WorkflowRun->create).
    method _runner_user_id () {
        my $user = $self->stash('current_user');
        return ref $user ? $user->{id} : undef;
    }

    # Who the record of processed steps (Registry::DAO::WorkflowRunStep) says did it: a visitor is nobody.
    method _by () { return { person => $self->_runner_user_id } }

    method new_run ( $workflow, $config //= {} ) {
        my $dao = $self->dao;
        confess "Missing workflow parameter" unless $workflow;
        
        my $first_step = $workflow->first_step($dao->db)
          or confess "Workflow ${\ $workflow->slug} has no first step";

        my $run = $workflow->new_run( $dao->db, { %$config, system => undef, started_by => $self->_started_by, runner_user_id => $self->_runner_user_id } );
        # Bound before its first step runs: a signed-in starter by the `user`
        # written below, anyone else by this session.
        $self->_bind_to_session($run) unless ref $self->stash('current_user');

        # Only a form is checked for its token. A GET may be a link that anyone sent, so its first step is
        # given nothing of the address but the names it says a link may carry. Nor is a step that is a page and
        # nothing more given a form here, where the promise it may answer with is dropped (?_method=GET, a callcc).
        my $sent      = $self->req->params->to_hash;
        my $page_only = $first_step->can('page_only') && $first_step->page_only;
        $sent = { map { exists $sent->{$_} ? ( $_ => $sent->{$_} ) : () } $first_step->link_may_carry }
            if $page_only || uc( $self->req->method ) ne 'POST';

        my $is_unanswered = !grep { $_ ne 'csrf_token' } keys %$sent;
        $run->process( $dao->db, $first_step, $self->_apply_server_owned_data( $sent, $run ), $self->_by, is_unanswered => $is_unanswered );
        return $run;
    }

    # Request params are merged into a run's data verbatim, on every step, so
    # any key the server owns has to be re-derived from the request rather than
    # trusted. __tenant_slug alone selects the seller's Stripe account the
    # charge is made on, and the revenue-share rate; user_id decides whose enrollment
    # and whose charge this is, and user names the same person for the steps
    # that read the acting user off the run. All are dropped when there is
    # nothing to derive -- an absent session is not a licence to invent a user.
    method _apply_server_owned_data ( $data, $run = undef ) {
        # Deleting the exact key is not enough. This runs on the FLAT param
        # hash; expand_form_params runs afterwards, inside WorkflowStep, and
        # rebuilds bracketed keys into nested structure -- its bracket branch
        # does `$ref->{$p} = {} unless ref $ref->{$p} eq 'HASH'`, which
        # destroys whatever scalar we set here and replaces it with data the
        # client chose. So user_id[!=]=<uuid> survived this method untouched
        # and then overwrote the authenticated user_id downstream.
        #
        # The result is not merely a wrong value. Both keys are used as
        # SQL::Abstract WHERE values, where a hashref is an OPERATOR rather
        # than a value: family_id => { '!=' => $x } renders `family_id != ?`
        # and matches every other family in the tenant.
        # selected_offer_version joins them: only the signup step that lists
        # the platform's published offers may write it, after checking the
        # posted version is one of them. Provisioning grants the version it
        # names, so a client-authored one is an offer of the client's choosing.
        # user is on that list for the same reason: the five parent steps take
        # $user->{id} as the family_id their ownership checks match on, so a
        # user[id]= of a client's choosing picks the family this request acts
        # for. The alternation matches the bare key and the bracketed form.
        # __remote_address joins the list for the same reason: the tenant-signup
        # commit counts recent provisionings from the caller's address to bound
        # the clone cost, and a client-supplied address is a rate limit the
        # client sets for itself. stripe_account_id is the seller account a
        # payment snapshots; only the server resolves it, from the seller row.
        # tenant is the id signup provisioning writes; a posted one would read
        # as already provisioned and hand the run someone else's tenant.
        # change_hold, change_entitlement_id, change_destination_id and change_targets are what the
        # change steps decide; the charge reads change_hold.charge_cents as the amount owed. change_outcome
        # is what decide worked out, and change_refund and change_resettle what complete-change asks of Stripe.
        # change_needs_admin marks a paid change an admin must settle.
        # refund_entitlement_id is the booking a refund is asked of; only the
        # refund chooser writes it, once the booking is the asker's. The refund's
        # outcome, approval, decline and refusal are the refund steps' to write.
        # owed_payment is what OneTimePayment charges -- amount, offer version
        # and plan, written by the step before it -- and owed_payment_id the
        # payment it started; a posted one is a price of the client's choosing.
        # __driver is the run driver's failure record; a planted one could hide
        # a halted run or fake one. stripe_event_id names the stored Connect
        # event an entitlement-stripe-move run applies; only the endpoint sets it.
        # retry is a step's signal to fail a driver attempt; planted, it halts the run.
        # booking_hold names the hold a booking's completion converts; only HoldSeats writes it.
        # agreed_terms_version is the /terms version a booking is stamped with;
        # only Registry::Terms::record_agreement writes it.
        # booking_refund names the payment CompleteBooking refunds; only it writes it.
        # cart_lines is a session cart's children, sessions, prices and plans;
        # only SessionCart writes it, once every line is one it would offer.
        # cart_holds names the hold each cart line converts; only HoldSessionSeats writes it.
        # waitlist_entry_id names the offered entry whose run may take the queue's seat; only the offer sets it.
        # checkout_outcome is each cart line booked or refunded; only CompleteSessionCheckout writes it.
        # subscription, setup_intent_id and payment_method_id: signup takes no card and runs no subscription.
        # payment_attempts counts a signup's presses of the commit button; only TenantPayment writes it.
        # payment_user_id is who a payment is made for when that is not the one acting (a change staff run); only PayChangeDifference writes it.
        # redirect, stay, next_step, errors, field_errors, _validation_errors and template_data are what a step
        # returns to say where the run goes and what is shown, and step_outcome how it ended (WorkflowRun->process).
        # The base step returns what it was sent, so a posted one would speak for it. _page_note is the signed note in the form of a page (see _note_sent).
        for my $key ( keys %$data ) {
            delete $data->{$key}
                if $key =~ /\A(?:user|user_id|payment_user_id|__tenant_slug|selected_offer_version|__remote_address|stripe_account_id|tenant|change_hold|change_outcome|change_refund|change_resettle|change_entitlement_id|change_destination_id|change_targets|change_needs_admin|owed_payment|owed_payment_id|__driver|retry|stripe_event_id|refund_entitlement_id|refund_outcome|refund_approved|refund_declined|refund_refused|change_approved|change_declined|change_refused|decision_state|decision_run_id|booking_hold|agreed_terms_version|booking_refund|cart_lines|cart_holds|checkout_outcome|waitlist_entry_id|offered_line|checkout_requeued|subscription|setup_intent_id|payment_method_id|payment_attempts|redirect|stay|next_step|errors|field_errors|_validation_errors|template_data|step_outcome|_page_note)(?:\[|\z)/;
        }

        # Mojolicious fills remote_address from X-Forwarded-For only in
        # reverse-proxy mode, where the connection peer is a trusted proxy;
        # reading the header directly here would let any client rotate it.
        # render.yaml sets MOJO_REVERSE_PROXY=1 for exactly this.
        if ( my $ip = $self->tx->remote_address ) {
            $data->{__remote_address} = $ip;
        }

        # The platform tenant sells through the shared steps like any other, so
        # registry is stamped too; the payment step finds the seller by it.
        my $tenant_slug = $self->tenant;
        if ($tenant_slug) {
            $data->{__tenant_slug} = $tenant_slug;
        }
        else {
            delete $data->{__tenant_slug};
        }

        my $current_user = $self->stash('current_user');
        my $user_id = ref $current_user ? $current_user->{id} : undef;
        if ($user_id) {
            $data->{user_id} = $user_id;
            $data->{user}    = $current_user;
        }
        else {
            delete $data->{user_id};
            delete $data->{user};
        }

        # Steps read the acting user off the run rather than off the request --
        # the parent drop and transfer steps take $run->data->{user} -- and a
        # run's data is written only from step RESULTS, which never carry it.
        # Seeding it here, on every request, is what puts it there, and puts
        # the value this method just derived rather than one a step echoed
        # back from a form. Nothing is written when there is no session user:
        # an absent session neither invents a user nor rewrites the run's.
        $run->update_data( $self->dao->db, { user => $data->{user} } )
          if $run && $data->{user};

        # Likewise the serving tenant: a step that reads the run's tenant (plan
        # authorship) gets this request's, even when no earlier step echoed it.
        $run->update_data( $self->dao->db, { __tenant_slug => $data->{__tenant_slug} } )
          if $run && $data->{__tenant_slug};

        return $data;
    }

    method _record_signed_in_user ( $run, $step ) {
        # If the authenticated user is not yet recorded in this run's data,
        # store them now so that the account-check step can render the
        # "already logged in" branch.
        #
        # This mutates run data on a GET. It is safe: idempotent (guarded by
        # !$run->data->{user_id}), scoped to an AccountCheck step (by class, not
        # slug: in-studio-booking's is `account`), and merely records the
        # already-authenticated session user — no external effect.
        return $run unless $step && $step isa Registry::DAO::WorkflowSteps::AccountCheck;
        my $current_user = $self->stash('current_user');
        return $run unless ref $current_user && $current_user->{id} && !$run->data->{user_id};
        $run->update_data( $self->dao->db, { user_id => $current_user->{id},
            user_name => $current_user->{name} || '', user_email => $current_user->{email} || '' } );
        return $run;
    }

    # Who is asking, as the gate judges them: the session-derived started_by and the signed-in user's id.
    method _runner () {
        my $user = $self->stash('current_user');
        return ( started_by => $self->started_by, user_id => ref $user ? $user->{id} : undef );
    }

    method index() {
        my $dao = $self->dao;
        # The root route names no workflow: which storefront to serve depends on
        # who is asking. Everything else routes with an explicit slug.
        my $workflow_slug = $self->param('workflow')
          // $self->app->storefront_workflow( $self->dao('registry')->db, $self->tenant, $self->_runner )
          // return $self->render_not_included;    # fail closed: no storefront passes can_run
        my $workflow = $self->workflow($workflow_slug);

        # The row-based gate here as well as on /:workflow: `/` and the /admin
        # routes name their workflow in the route, not the URL, and never pass
        # through that guard.
        return unless $self->require_workflow_role( $workflow_slug, continuing => $self->resumes_run($workflow_slug) );

        # Backwards compatibility: if a {workflow}/index template exists,
        # use the old rendering path (no auto-run).
        my $index_template = $workflow_slug . '/index';
        if ($self->app->renderer->template_path({ template => $index_template, format => 'html', handler => 'ep' })) {
            # A first step that knows what its page says before any run exists
            # (signup's waitlist and held place) says it, to the requester it is
            # told of; it answers a requester it refuses with a refusal alone.
            my $first = $workflow->first_step($dao->db);
            my $landing = $first && $first->can('landing_data')
                ? $first->landing_data( $dao->db, $self->req->params->to_hash, requester => $self->requester, log => $self->app->log ) : {};
            return $self->render_forbidden if $landing isa Registry::Refusal;
            return $self->render(
                template => $index_template,
                action   => $self->url_for('workflow_start'),
                %$landing,
            );
        }

        # Auto-run path: find or create a run and render the first step
        # directly with a live run ID, enabling callcc buttons and filter
        # forms without a separate POST step.
        my $run = $self->_find_or_create_run($workflow);

        # The step the run is WAITING ON, not the one it has just left.
        # new_run processes the first step with the request's params, so a link
        # carrying enough to complete it advances the run there and then -- the
        # parent dashboard's Drop and Transfer links pass enrollment_id, and
        # SelectEnrollmentForDrop completes on exactly that. Rendering
        # latest_step put the finished step back on screen with its form aimed at
        # itself, and posting that form hit process_workflow_run_step's "Wrong
        # step expected" die: a 500 on the only route a parent has to drop an
        # enrolment.
        #
        # next_step falls back to first_step when the pointer has not moved (a
        # step that returned `stay` does not advance it), so the ordinary
        # first-visit case is unchanged. latest_step is kept behind it for a run
        # that has finished, where there is no next step to show.
        my $step = $run->next_step($dao->db)
            || $run->latest_step($dao->db)
            || $workflow->first_step($dao->db);

        return unless $step;
        # session-checkout starts at its account step.
        $run = $self->_record_signed_in_user( $run, $step );

        my $data_json = Mojo::JSON::encode_json($run->data || {});
        my $errors_json = Mojo::JSON::encode_json($self->flash('validation_errors') || []);

        # The request's params, the way get_workflow_run_step passes them. Without
        # them the storefront's filter bar did nothing: it submits GET to "/",
        # which lands here, and ProgramListing reads `location` and
        # `program_type` out of exactly this argument. The selects still marked
        # the chosen option, because the template reads param() directly -- so the
        # screen showed a location selected above a list that had not been
        # narrowed at all.
        my $params = $self->req->params->to_hash;
        my $template_data = $self->_page_data( $step, $run, $params );
        return $self->reply->not_found if delete $template_data->{_not_found};
        $self->_drive_waiting($template_data);
        my $workflow_progress = $self->_get_workflow_progress($run, $step);

        $self->render(
            template => $workflow_slug . '/' . $step->slug,
            workflow => $workflow_slug,
            step     => $step->slug,
            status   => 200,
            action   => $self->url_for('workflow_process_step',
                workflow => $workflow_slug,
                run      => $run->id,
                step     => $step->slug),
            run      => $run,
            data_json => $data_json,
            errors_json => $errors_json,
            workflow_progress => $workflow_progress,
            $self->_given_step_data( $workflow_slug . '/' . $step->slug, $template_data ),
        );
    }

    # How the template $name is given what its step prepared. A page of the theme gets it whole, under one
    # key, so that no field called status, title or action takes the place of the page's own. An .ep file
    # reads each field from the stash, so it gets those that may be there.
    method _given_step_data ( $name, $data ) {
        return $self->page_for($name) ? ( step_data => $data ) : $self->_as_variables($data);
    }

    method _find_or_create_run ($workflow) {
        my $dao = $self->dao;
        my $session_key = "workflow_run_${\$workflow->slug}";

        # Check session for an existing run ID
        my $run_id = $self->session->{$session_key};
        my ($had)  = $run_id ? $dao->find( WorkflowRun => { id => $run_id } ) : ();
        my $first  = $workflow->first_step( $dao->db );
        my $run_on = $first ? $first->run_to_resume( $dao->db, $had, $self->req->params->to_hash ) : $had;
        return $run_on if $run_on && $run_on->resumable( $dao->db ) && $self->_may_act_on($run_on);

        # Create a new run and store in session
        my $run = $self->new_run($workflow);
        $self->session->{$session_key} = $run->id;
        return $run;
    }

    # %config goes into the new run, as the run it was called from.
    method start_workflow (%config) {
        my $dao = $self->dao;
        my $workflow_slug = $self->param('workflow')
          // $self->app->storefront_workflow( $self->dao('registry')->db, $self->tenant, $self->_runner )
          // return $self->render_not_included;    # fail closed: no storefront passes can_run
        # Same gate as index(), for the same routes.
        return unless $self->require_workflow_role($workflow_slug);
        my $workflow = $self->workflow($workflow_slug);

        # A page and nothing more (the platform's screens): its GET is all
        # there is, so a POST starts no run and changes nothing.
        my $first = $workflow->first_step( $dao->db );
        if ( $first && $first->can('page_only') && $first->page_only ) {
            $self->res->headers->allow('GET');
            return $self->render( text => 'Method Not Allowed', status => 405 );
        }

        # A first step that fails (a refused class, a dying process) surfaces as the error it is.
        my $run = $self->new_run( $workflow, \%config );

        # Get the next step
        my $next_step = $run->next_step($dao->db);
        unless ($next_step) {
            # If there's no next step but we have a step, we might be at the end already
            return $self->_go_home if $run->latest_step($dao->db);
            
            die "Workflow (${\ $workflow->slug}) unable to process";
        }
        
        $self->redirect_to(
            $self->url_for(
                'workflow_step',
                workflow => $workflow->slug,    # at / the address names none
                run      => $run->id,
                step     => $next_step->slug,
            )
        );
    }

    method get_workflow_run_step {
        my $dao = $self->dao;

        # A well-formed uuid that matches no row. The route constraint keeps
        # non-uuid shapes out; this is the other half -- an id that casts fine
        # and names nothing. It used to fall through to `$run->data` and produce
        # `Can't call method on an undefined value`, which then cascaded into
        # `Could not render a response` because the error path itself failed.
        # #431.
        my $run = $self->run() or return $self->reply->not_found;
        my $workflow = $self->workflow();

        # Find the step that matches the URL parameter, not just the latest step
        my $requested_step_slug = $self->param('step');
        my $step = Registry::DAO::WorkflowStep->find($dao->db, {
            workflow_id => $workflow->id,
            slug => $requested_step_slug
        });

        # Fallback to latest step if the requested step isn't found
        $step ||= $run->latest_step($dao->db) || $run->next_step($dao->db);

        # Stripe sends the parent back here with a GET after confirmPayment,
        # appending payment_intent/redirect_status to return_url. Re-rendering
        # the card form would strand them on a paid-but-unconfirmed page, so
        # hand the intent to the step exactly as the POST path does.
        #
        # Gated on the step actually handling payment callbacks, so appending
        # ?payment_intent= to any other step's URL cannot advance a run on a GET.
        # Safe to repeat: the intent is checked for ownership and captured amount
        # before anything settles, and completing a payment is idempotent -- the
        # payment_intent.succeeded webhook completes it the same way.
        if ( $step && $step->can('handle_payment_callback')
             && ( my $intent = $self->param('payment_intent') ) ) {
            return $self->_process_step( $run, $step,
                { payment_intent_id => $intent } );
        }

        $run = $self->_record_signed_in_user( $run, $step );

        # Get data for rendering.
        #
        # Both shapes, because they had different readers and only one was
        # served. A step that refuses gets its errors flashed and the caller
        # redirected here; every workflow template reads stash('errors'), and
        # only errors_json was passed -- so the refusal never reached the page
        # and the button looked like it had done nothing. The tenant-signup
        # rate limit is the refusal that made this visible.
        my $errors = $self->flash('validation_errors') || [];

        # Pass query params to prepare_template_data so step classes can
        # load section-specific data (e.g., admin dashboard filters).
        return $self->_render_asked_step( $run, $step, $errors, $self->req->params->to_hash );
    }

    # The step that the address names, with these errors. %also is what its template is given besides.
    method _render_asked_step ( $run, $step, $errors, $params = {}, %also ) {
        my $dao = $self->dao;
        my $data_json = Mojo::JSON::encode_json($run->data || {});
        my $errors_json = Mojo::JSON::encode_json($errors);

        # Get workflow progress data
        my $workflow_progress = $self->_get_workflow_progress($run, $step);
        my $template_data = $self->_page_data( $step, $run, $params );
        # A step answers _not_found for a request it has nothing for (an unknown section).
        return $self->reply->not_found if delete $template_data->{_not_found};
        $self->_drive_waiting($template_data);

        # If the step returned a _section key, render that section's
        # sub-template instead of the main step template.
        my $section = delete $template_data->{_section};
        my $workflow_slug = $self->param('workflow');
        my $step_slug = $self->param('step');
        my $template = $section
            ? $workflow_slug . '/' . $section
            : $workflow_slug . '/' . $step_slug;

        return $self->render(
            template => $template,
            workflow => $workflow_slug,
            step     => $step_slug,
            errors   => $errors,
            status   => 200,
            action   => $self->url_for('workflow_process_step',
                workflow => $workflow_slug,
                run => $self->param('run'),
                step => $step_slug),
            outcome_definition_id => $step->outcome_definition_id,
            run => $run,
            data_json => $data_json,
            errors_json => $errors_json,
            workflow_progress => $workflow_progress,
            %also,
            $self->_given_step_data( $template, $template_data ),
        );
    }

    # The theme's page whose form this request sent, or undef: for an .ep page, and for a GET, because
    # Stripe's return is one, and a page made for a form must not be what a reload of that address shows.
    method _page_posted_from () {
        return undef if $self->req->method ne 'POST';
        return $self->page_for( $self->param('workflow') . '/' . $self->param('step') );
    }

    # The note in the form that was sent, or undef unless it was made for a form of this page in this run.
    method _note_sent ( $run, $page ) {
        my $note = Registry::FormNote->open( $self->app->secrets->[0], $self->req->params->to_hash->{_page_note} ) // return undef;
        my $is_ours = $note->{run} eq $run->id && $note->{page} eq $page->{name} && ( $page->{contract}{forms} // {} )->{ $note->{form} };
        return $is_ours ? $note : undef;
    }

    # Adds to $data, the answers sent to $step from its $page, what the form did not show. Some steps take an
    # answer that was not sent for a blank one, and a page may leave out any field that is not required, so
    # each of those gets the value it has now. The form's note says what it showed: a field that it did show
    # and that was not sent was left blank. Without a note nothing is added. Call this before
    # _apply_server_owned_data, which drops the names that no form may send.
    method _add_unshown ( $run, $step, $page, $data ) {
        my $note    = $self->_note_sent( $run, $page ) // return;
        my $fields  = $page->{contract}{forms}{ $note->{form} }{fields} // {};
        my %is_told = map { $_ => 1 } $note->{fields}->@*, map {/\A([^\[]+)/} keys %$data;
        my @unshown = grep { !$is_told{$_} && !( $fields->{$_} // {} )->{required} } keys %$fields or return;

        # A failure here has to end the request, because the step would erase what could not be read.
        my $now = $self->page_answers( $page, $self->_page_data( $step, $run ) )->{ $note->{form} } // {};
        for my $field (@unshown) {
            my $answer = $now->{$field};
            my @texts  = map {"$_"} grep { defined && length } ref $answer eq 'ARRAY' ? @$answer : $answer;
            $data->{$field} = @texts > 1 ? \@texts : $texts[0] if @texts;
        }
        return;
    }

    # Answers a refused form of $page with the page itself, which holds all that was typed. So nothing that
    # was typed is kept anywhere. $result is what the step gave.
    method _render_refusal ( $run, $step, $page, $result ) {
        my %field_errors = ( $result->{field_errors} // {} )->%*;
        my @errors;
        for my $error ( ( $result->{_validation_errors} || $result->{errors} )->@* ) {
            my $of_base = ref $error eq 'HASH';
            push @errors, $of_base ? $error->{message} : $error;
            $field_errors{ $error->{field} } //= $error->{message} if $of_base;
        }

        my $typed = $self->req->params->to_hash;
        my $note  = $self->_note_sent( $run, $page );
        delete $typed->@{qw( csrf_token _page_note )};
        return $self->_render_asked_step( $run, $step, \@errors, {}, refused => {
            form         => $note && $note->{form},
            shown        => $note && $note->{fields},
            errors       => \@errors,
            field_errors => \%field_errors,
            typed        => $typed,
        } );
    }

    method process_workflow_run_step {
        my $dao = $self->dao;

        # Same refusal as the GET, through the same run() -- a POST is what a
        # crawler replaying a form does (#431), and what advances a run.
        # An admin's save in the page editor ends here when another admin signed in meanwhile.
        my $run = $self->run() or return $self->typed_text_back( run_is_not_theirs => 1 ) || $self->reply->not_found;

        # if we're done, stop now. An earlier form of a run whose last page says what was done, such as a
        # booking that was made while its person waited, still leads there.
        my $posted = $self->param('step');
        my $last   = $run->completed( $dao->db ) && $run->latest_step( $dao->db );
        return $self->_go_home if $last && ( $posted eq $last->slug || !$last->only_tells( $dao->db ) );

        # we're not done so process the next step
        my ($step) = $last || $run->next_step( $dao->db );
        die "No step found" unless $step;

        # A step behind the run: an edit when the run's step offers one there, else a
        # replay (back button, double submit), which changes nothing. Both go to where the run is.
        if ( $posted ne $step->slug ) {
            my $show  = $step->slug;
            my $asked = Registry::DAO::WorkflowStep->find( $dao->db, { workflow_id => $run->workflow_id, slug => $posted } );

            # Another choice from the list that this run began with.
            return $self->start_workflow( continuation_id => $run->continuation_id ) if $asked && $asked->is_list;

            # A record from a list that is saved, and its form sent again, as from a page the Back button
            # showed. The last page would say that this was saved.
            return $self->render( template => 'saved-before', last_step => $step->slug )
                if ( $last || $run->rests( $dao->db ) ) && $self->workflow->first_step( $dao->db )->is_list;

            if ( $step->can('revises') ) {
                my $data = $self->req->params->to_hash;
                my $page = $asked && $self->_page_posted_from;
                $self->_add_unshown( $run, $asked, $page, $data ) if $page && grep { $_ eq $posted } $step->revises($run);
                $self->_apply_server_owned_data( $data, $run );
                if ( my $refused = $run->revise( $dao->db, $step, $posted, $data, $self->_by ) ) {
                    if ($page) {

                        # Read again, because what the step wrote before it refused was undone.
                        return $self->_render_refusal( $self->run, $asked, $page, $refused );
                    }
                    $self->flash( validation_errors => $refused->{_validation_errors} || $refused->{errors} );
                    $show = $posted;
                }
            }
            return $self->redirect_to( $self->url_for(
                'workflow_step', workflow => $self->param('workflow'), run => $run->id, step => $show ) );
        }

        my $data = $self->req->params->to_hash;
        
        # Special validation for review step
        if ($step->slug eq 'review') {
            unless ($data->{terms_accepted}) {
                $self->flash(validation_errors => ['Terms of Service must be accepted to continue']);
                return $self->redirect_to($self->url_for);
            }
            
            # Validate that required data exists
            my $run_data = $run->data || {};
            my @missing_fields;
            
            # Check organization info
            push @missing_fields, 'Organization name' unless $run_data->{name} || $run_data->{organization_name};
            push @missing_fields, 'Contact email' unless $run_data->{billing_email} || $run_data->{admin_email};
            push @missing_fields, 'Admin name' unless $run_data->{admin_name};
            push @missing_fields, 'Admin email' unless $run_data->{admin_email};
            
            if (@missing_fields) {
                $self->flash(validation_errors => [
                    'Missing required information: ' . join(', ', @missing_fields)
                ]);
                return $self->redirect_to($self->url_for);
            }
        }

        my $page = $self->_page_posted_from;
        $self->_add_unshown( $run, $step, $page, $data ) if $page;
        return $self->_process_step( $run, $step, $data );
    }

    # Run a step and render whatever it hands back. Shared by the POST path and
    # by the Stripe return leg, which arrives as a GET.
    method _process_step ( $run, $step, $data ) {
        $self->_apply_server_owned_data( $data, $run );

        # A step may limit how often all people of a tenant press what this form asks for. Whether they must wait, only the server says.
        delete $data->{_must_wait};
        if ( my $most = $step->can('most_in_a_minute') && $step->most_in_a_minute($data) ) {
            $data->{_must_wait} = 1 if $self->rate_limiter->seconds_to_wait( join( ':', 'step', $self->tenant, $step->slug ), $most );
        }

        my $result = $run->process( $self->dao->db, $step, $data, $self->_by );

        # Steps that talk to Stripe hand back a promise rather than a hashref;
        # the response can only be rendered once it settles. render_later keeps
        # Mojolicious from closing the transaction in the meantime.
        if ( $result isa Mojo::Promise ) {
            # The controller holds its transaction weakly. Without this it goes with a browser that has left, and
            # what comes of the promise dies of that.
            my $tx = $self->render_later->tx;
            return $result->then(
                sub ($resolved) { $self->_render_step_result( $run, $step, $resolved ) },
                sub ($error) {
                    $self->app->log->error("Workflow step failed: $error");
                    $self->render( text => 'Workflow error', status => 500 );
                },
            )->finally( sub { undef $tx } );
        }

        return $self->_render_step_result( $run, $step, $result );
    }

    # Names that say what is rendered and how, or that this controller gives a page itself. Mojolicious runs
    # an argument named inline as Perl, and self and c are the controller in every template. The last line is
    # what the application keeps in the stash about the request and the page: current_user says who is asking.
    my %IS_NO_DATA = map { $_ => 1 } qw(
        action app cb controller data extends format handler inline json layout namespace path template text variant
        run step workflow errors_json data_json workflow_progress outcome_definition_id self c
        current_user tenant request_started title_html refused
    );

    # The names by which a step's page data directs this controller.
    my @DIRECTIONS = qw( _not_found _section resume_run_ids status );

    # What $step gives its page, in a hash of its own. A run holds whatever was posted to it, and most steps
    # give their page all of that, so a direction the run's data has is not taken for the step's.
    method _page_data ( $step, $run, @params ) {
        my %data = ( $step->prepare_template_data( $self->dao->db, $run, @params ) // {} )->%*;
        delete $data{$_} for grep { exists( ( $run->data // {} )->{$_} ) } @DIRECTIONS;
        return \%data;
    }

    # The entries of $data that may be arguments of render: those that a template can have as variables, and
    # that take the place of nothing. An answer posted under another name is still in data_json.
    method _as_variables ($data) {
        my $stash = $self->stash;
        return map { $_ => $data->{$_} } grep { /\A[a-zA-Z]\w*\z/a && !$IS_NO_DATA{$_} && !exists $stash->{$_} } keys %$data;
    }

    # A page that found runs whose wait is over (a request moot because its booking ended) names them;
    # each is queued to find that out.
    method _drive_waiting ($template_data) {
        for my $id ( @{ $template_data->{resume_run_ids} // [] } ) {
            my ($waiting) = $self->dao->find( WorkflowRun => { id => $id } );
            $self->_drive_later( $waiting, 'decision' ) if $waiting;
        }
    }

    # Queues the run's driver (Job::ContinueWorkflowRun) to carry it on with
    # nobody present; one job waits per run. A queue
    # that refuses is logged and put before the tenant's admins.
    method _drive_later ( $run, $what = 'checkout' ) {
        # The tenant being served: the run is one of its own, whatever its data says.
        my $slug = $self->tenant // 'registry';
        try {
            Registry::Job::ContinueWorkflowRun->enqueue( $self->app->minion, $slug, $run->id, now => $what eq 'decision' );
        }
        catch ($e) {
            $self->app->log->error( 'Workflow: could not queue continue_workflow_run for run '
                  . $run->id . ': ' . ( $e =~ s/\s+\z//r ) );
            require Registry::DAO::Notification;
            my $detail = $what eq 'decision'
                ? 'was waiting on an admin\'s decision, which is made'
                : 'has Stripe work to finish (such as a refund)';
            Registry::DAO::Notification->alert_admins( $self->dao->db,
                "A $what was not carried on: finish it by hand",
                sprintf( 'Workflow run %s %s but its driver could not be queued. Continue it by hand.', $run->id, $detail ),
                { workflow_run_id => $run->id } );
        }
    }

    method _render_step_result ( $run, $step, $result ) {
        my $dao = $self->dao;

        # A step that could not finish its Stripe work (a refund that failed)
        # asks to be retried; nobody may come back, so the run's driver does.
        $self->_drive_later($run) if $result->{retry};

        # A step that settled what another run was waiting on (an admin's decision)
        # names it; its driver queues now that the step has committed.
        if ( $step->can('parked_run') && ( my $parked = $step->parked_run($result) ) ) {
            my ($waiting) = $dao->find( WorkflowRun => { id => $parked } );
            $self->_drive_later( $waiting, 'decision' ) if $waiting;
        }

        # Check for validation errors from workflow steps.
        # Steps may use either '_validation_errors' or 'errors' key.
        my $validation_errors = $result->{_validation_errors} || $result->{errors};
        if ($validation_errors) {
            if ( my $page = $self->_page_posted_from ) {
                return $self->_render_refusal( $run, $step, $page, $result );
            }

            if ($self->is_htmx_request) {
                # HTMX: re-render current step (a fragment) with errors
                my $workflow_slug = $self->param('workflow');
                my $step_slug    = $self->param('step');
                my $template_data = $self->_page_data( $step, $run );
                return $self->render(
                    template    => $workflow_slug . '/' . $step_slug,
                    errors_json => Mojo::JSON::encode_json($validation_errors),
                    action      => $self->url_for('workflow_process_step',
                        workflow => $workflow_slug,
                        run      => $self->param('run'),
                        step     => $step_slug),
                    run         => $run,
                    $self->_given_step_data( $workflow_slug . '/' . $step_slug, $template_data ),
                );
            }

            # No JS: store errors in flash for retrieval on redirect
            $self->flash(validation_errors => $validation_errors);
            return $self->redirect_to($self->url_for);
        }

        # Step requested an external redirect (e.g. to /auth/magic-link-sent
        # after account creation). The workflow pointer stays on the current
        # step so the user can resume after authenticating.
        if ($result->{redirect}) {
            return $self->redirect_to($result->{redirect});
        }

        # Check for stay -- step wants to remain on the current page.
        # Render directly instead of redirecting so template_data from
        # the step result reaches the template (redirect loses POST context).
        if ($result->{stay}) {
            my $template_data = {
                %{ $self->_page_data( $step, $run ) },
                %{ $result->{template_data} || {} },
            };
            my $workflow_slug = $self->param('workflow');
            my $step_slug = $self->param('step');

            my $data_json = Mojo::JSON::encode_json($run->data || {});
            my $errors_json = Mojo::JSON::encode_json(
                $result->{errors} || $self->flash('validation_errors') || []
            );
            my $workflow_progress = $self->_get_workflow_progress($run, $step);

            return $self->render(
                template          => $workflow_slug . '/' . $step_slug,
                workflow          => $workflow_slug,
                step              => $step_slug,
                status            => 200,
                action            => $self->url_for('workflow_process_step',
                    workflow => $workflow_slug,
                    run      => $self->param('run'),
                    step     => $step_slug),
                run               => $run,
                data_json         => $data_json,
                errors_json       => $errors_json,
                workflow_progress => $workflow_progress,
                $self->_given_step_data( $workflow_slug . '/' . $step_slug, $template_data ),
            );
        }

        # A step with nothing to ask this run (a change's pay step on a zero
        # fee) is processed rather than shown; one that refuses is shown.
        while ( !$run->completed( $dao->db ) ) {
            my $next = $run->next_step( $dao->db );
            last unless $next && $next->can('nothing_to_ask') && $next->nothing_to_ask( $dao->db, $run );
            my $passed = $run->process( $dao->db, $next, {}, $self->_by );
            # Not waited on here: Stripe work in flight (a promise, such as a
            # refund) that fails, or a step asking to be retried, is finished
            # by the run's driver, which re-enters the step; its work is keyed.
            # Queued only then, so a driver never races work that succeeds.
            if ( $passed isa Mojo::Promise ) {
                $passed->then(
                    sub ($settled) { $self->_drive_later($run) if ref $settled eq 'HASH' && $settled->{retry} },
                    sub (@)        { $self->_drive_later($run) },
                );
            }
            elsif ( ref $passed eq 'HASH' && $passed->{retry} ) { $self->_drive_later($run) }
            last if ref $passed ne 'HASH' || $passed->{errors} || $passed->{stay} || $passed->{redirect};
        }

        # if we're still not done, redirect to the next step
        if ( !$run->completed( $dao->db ) ) {
            my ($next) = $run->next_step( $dao->db );

            unless ($next) {
                $self->app->log->error("Workflow run " . $run->id
                    . " is not completed but has no next step");
                return $self->render(text => 'Workflow error', status => 500);
            }

            my $next_url = $self->url_for( step => $next->slug );

            if ($self->is_htmx_request) {
                # HTMX: render next step (a fragment), push URL
                $self->htmx->res->push_url($next_url);
                my $workflow_slug = $self->param('workflow');
                my $template_data = $self->_page_data( $next, $run );
                my $workflow_progress = $self->_get_workflow_progress($run, $next);
                return $self->render(
                    template          => $workflow_slug . '/' . $next->slug,
                    workflow          => $workflow_slug,
                    step              => $next->slug,
                    action            => $self->url_for('workflow_process_step',
                        workflow => $workflow_slug,
                        run      => $self->param('run'),
                        step     => $next->slug),
                    run               => $run,
                    data_json         => Mojo::JSON::encode_json($run->data || {}),
                    errors_json       => Mojo::JSON::encode_json([]),
                    workflow_progress => $workflow_progress,
                    $self->_given_step_data( $workflow_slug . '/' . $next->slug, $template_data ),
                );
            }

            # No JS: traditional redirect
            return $self->redirect_to($next_url);
        }

        # if this is a continuation, redirect to the continuation
        if ( $run->has_continuation ) {
            my ($parent_run)  = $run->continuation( $dao->db );
            my ($workflow)    = $parent_run->workflow( $dao->db );
            # Use next_step if parent has one, otherwise re-render latest step
            # (handles single-step parent workflows like the tenant storefront)
            my ($step)        = $parent_run->next_step( $dao->db )
                             || $parent_run->latest_step( $dao->db );
            my $url           = $self->url_for(
                'workflow_step',
                workflow => $workflow->slug,
                run      => $parent_run->id,
                step     => $step->slug,
            );
            return $self->redirect_to($url);
        }

        return $self->_go_home;
    }

    # A finished run with nowhere to return to sends its person home (home_url: their
    # home, or / with none or nobody signed in), never anywhere the request names. An
    # HTMX post is told with HX-Redirect, since it would follow a 302 and swap the
    # whole home into the form's target.
    method _go_home () {
        my $home = $self->home_url;
        return $self->redirect_to($home) unless $self->is_htmx_request;
        $self->htmx->res->redirect($home);
        return $self->rendered(204);
    }

    method get_outcome_definition {
        my $id = $self->param('id');
        my $dao = $self->dao;
        
        my $definition = Registry::DAO::OutcomeDefinition->find($dao->db, { id => $id });
        
        if (!$definition) {
            return $self->render(json => { error => 'Outcome definition not found' }, status => 404);
        }
        
        return $self->render(json => $definition->schema);
    }
    
    method validate_outcome {
        my $dao = $self->dao;
        my $json = $self->req->json;
        
        my $outcome_id = $json->{outcome_definition_id};
        my $data = $json->{data};
        
        my $step = Registry::DAO::WorkflowStep->new(outcome_definition_id => $outcome_id);
        my $validation = $step->validate($dao->db, $data);
        
        return $self->render(json => $validation);
    }
    
    # The subdomain preview and its availability.
    #
    # Answers about whichever the applicant gave: an explicit `subdomain` if they
    # typed one, otherwise the slug derived from the organisation name. That
    # distinction is the point of #443's UX half -- a derived slug silently
    # became name_1 when the name was taken, so a squatted name looked like a
    # name nobody wanted, and the applicant never learned they could pick
    # another.
    method validate_subdomain {
        my $dao  = $self->dao;
        my $db   = $dao->db;
        my $base = Registry::Utility::BaseDomain::primary_base_domain();

        my $typed = $self->param('subdomain');
        my $name  = $self->param('name');

        unless ( ( defined $typed && length $typed ) || ( defined $name && length $name ) ) {
            return $self->render(
                inline      => '<span class="subdomain-slug">organization</span>.<%= $base_domain %>',
                format      => 'html',
                base_domain => $base,
            );
        }

        require Registry::DAO::Tenant;

        my ( $slug, $status, $text );

        if ( defined $typed && length $typed ) {
            # Their own choosing, normalised rather than rejected: somebody
            # typing "Clay Studio" into a subdomain box means clay_studio, and
            # refusing it would be pedantry.
            $slug = Registry::DAO::Tenant->slug_for_name($typed);

            if ( Registry::DAO::Tenant->slug_is_reserved($slug) ) {
                ( $status, $text ) = ( 'unavailable', 'Reserved -- please choose another' );
            }
            elsif ( Registry::DAO::Tenant->slug_exists( $db, $slug ) ) {
                # Named, not suffixed. An applicant who asked for `clay` is told
                # `clay` is gone, so they can pick `clay_pots` themselves rather
                # than discovering `clay_1` on the confirmation page.
                ( $status, $text ) = ( 'unavailable', 'Already taken -- please choose another' );
            }
            else {
                ( $status, $text ) = ( 'available', 'Available' );
            }
        }
        else {
            # Derived from the name, suffixed to something free, as before. The
            # applicant did not choose it, so there is nothing to refuse.
            $slug = $self->_generate_subdomain_slug( $db, $name );
            ( $status, $text ) = ( 'available', 'Available' );
        }

        return $self->render(
            inline => '<span class="subdomain-slug <%= $status_class %>"><%= $slug %></span>.<%= $base_domain %>'
                     . '<div class="subdomain-status <%= $status_class %>">'
                     . '<span class="status-icon"><%= $icon %></span>'
                     . '<%= $status_text %>'
                     . '</div>',
            format       => 'html',
            base_domain  => $base,
            slug         => $slug,
            status_class => $status,
            status_text  => $text,
            icon         => $status eq 'available' ? 'OK' : 'X',
        );
    }

    method _get_workflow_progress($run, $current_step) {
        my $dao = $self->dao;
        my $workflow = $run->workflow($dao->db);
        
        # Get all workflow steps in order
        my $steps = $workflow->get_ordered_steps($dao->db);
        
        return {} unless @$steps;
        
        # Find current step position
        my $current_position = 1;
        my $current_step_id = $current_step ? $current_step->id : undef;
        
        for my $i (0 .. $#$steps) {
            if ($steps->[$i]{id} eq $current_step_id) {
                $current_position = $i + 1;
                last;
            }
        }
        
        # Generate step names and URLs
        my @step_names;
        my @step_urls;
        my @completed_steps;
        
        for my $i (0 .. $#$steps) {
            my $step = $steps->[$i];
            my $step_number = $i + 1;
            
            # `label` is written for the person being walked through the
            # workflow. `description` is the note for whoever maintains it --
            # "Tenant users page" -- so it is only the fallback, ahead of a
            # title-cased slug.
            my $step_name = $step->{label};
            $step_name = $step->{description}
              unless defined $step_name && $step_name =~ /\S/;
            if (!$step_name) {
                $step_name = $self->_generate_step_name($step->{slug});
            }

            # ponytail: the component splits these on ',' (workflow-progress.js),
            # so one name carrying a comma would render as two steps and every
            # label after it would belong to the wrong one. Replacing it keeps
            # name and step aligned, which is the part that matters. Upgrade path
            # is a JSON attribute, which means changing both ends.
            $step_name =~ s/,/ /g;
            push @step_names, $step_name;
            
            # Generate URL for navigation (only for completed steps)
            my $step_url = '';
            if ($step_number < $current_position) {
                $step_url = $self->url_for(
                    'workflow_step',
                    workflow => $workflow->slug,
                    run => $run->id,
                    step => $step->{slug}
                );
                push @completed_steps, $step_number;
            } elsif ($step_number == $current_position) {
                # Current step - no URL needed but mark as accessible
                $step_url = '';
            } else {
                # Future step - no URL
                $step_url = '';
            }
            push @step_urls, $step_url;
        }
        
        return {
            current_step => $current_position,
            total_steps => scalar(@$steps),
            step_names => join(',', @step_names),
            step_urls => join(',', @step_urls),
            completed_steps => join(',', @completed_steps),
        };
    }
    
    method _generate_step_name($slug) {
        # Convert slug to human-readable name
        my $name = $slug;
        $name =~ s/-/ /g;
        $name =~ s/\b(\w)/\u$1/g;  # Title case
        return $name;
    }
    
    # The preview an applicant is shown must be the slug they will actually get,
    # so the derivation is Tenant's and this only adds the availability suffix.
    # It used to have its own copy that joined with hyphens and stripped
    # punctuation, while provisioning replaced whitespace and nothing else.
    method _generate_subdomain_slug($db, $name) {
        require Registry::DAO::Tenant;
        return Registry::DAO::Tenant->available_slug_for_name($db, $name);
    }
    
    method start_continuation {
        # The target is a workflow slug in its own right, so it needs the same
        # role check the /:workflow guard applies -- otherwise a callcc out of
        # any public storefront starts an admin run that the guard only
        # notices on the redirect back, after the first step has already run.
        return unless $self->require_workflow_role( $self->param('target') );

        # The source run must be the URL workflow's, as on the step routes.
        $self->run() or return $self->reply->not_found;

        my $dao = $self->dao;
        my $workflow = $dao->find(
            Workflow => {
                slug => $self->param('target')
            }
        );

        my $run = $self->new_run( $workflow,
            { continuation_id => $self->param('run') } );

        $self->redirect_to(
            $self->url_for(
                'workflow_step',
                workflow => $self->param('target'),
                run      => $run->id,
                step     => $run->next_step( $dao->db )->slug,
            )
        );
    }
}
