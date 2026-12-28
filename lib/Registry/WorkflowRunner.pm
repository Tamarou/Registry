# ABOUTME: Runs the steps of workflows for one person, for every caller, so that no check is in one caller and missing in another.
# ABOUTME: It knows no request, session or page address: the caller says who asks, and Registry::Controller->runner reads that off a request.
use 5.42.0;
use utf8;
use Object::Pad;

class Registry::WorkflowRunner :strict(params) {
    use Carp qw( confess croak );
    use Registry::FormNote;

    field $app            :param;                 # its log and its minion
    field $dao            :param;                 # the tenant's; held, because a handle dies with its DAO
    field $tenant         :param;                 # its slug
    field $user           :param = undef;         # { id, username, name, email, user_type, role }
    field $started_by     :param = 'anonymous';
    field $remote_address :param = undef;

    # An id that cannot be one names no run, and never reaches a query: there a hash would be an operator.
    my $RUN_ID = qr/\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i;

    # A slip of the caller dies: a name that $method does not know, and one it needs that is missing.
    my sub check_options ( $method, $given, $needed, $optional = [] ) {
        my %known = map { $_ => 1 } @$needed, @$optional;
        croak "$method has no option $_" for grep { !$known{$_} } sort keys %$given;
        croak "$method needs $_" for grep { !exists $given->{$_} } @$needed;
        return;
    }

    # Who the record of processed steps (Registry::DAO::WorkflowRunStep) says did it: a visitor is nobody.
    method _by () { return { person => $user ? $user->{id} : undef } }

    # Makes a run of $workflow, which waits at its first step. With continuation_id, that run waits until this one is
    # finished. Nobody owns the run of a visitor, so the caller notes whose it is, and then calls begin.
    method create_run ( $workflow, $opt = {} ) {
        confess 'Missing workflow parameter' unless $workflow;
        check_options( create_run => $opt, [], ['continuation_id'] );

        # Asked first, because a run is metered.
        $workflow->first_step( $dao->db ) or confess "Workflow ${\ $workflow->slug} has no first step";
        return $workflow->new_run( $dao->db, { %$opt, started_by => $started_by, runner_user_id => $user ? $user->{id} : undef } );
    }

    # Processes the first step of a run that create_run made, with { sent => \%params, is_form => $bool }.
    # Only a form was checked for its token. A link may come from anyone, so of what it carries the step gets nothing
    # but the names it says a link may carry. Nor is a step that is a page and nothing more given a form here,
    # where nobody waits for the promise it may answer with.
    method begin ( $run, $opt ) {
        check_options( begin => $opt, [qw( sent is_form )] );
        my $first = $run->workflow( $dao->db )->first_step( $dao->db );
        my $sent  = { $opt->{sent}->%* };
        $sent = { map { exists $sent->{$_} ? ( $_ => $sent->{$_} ) : () } $first->link_may_carry }
            if !$opt->{is_form} || ( $first->can('page_only') && $first->page_only );

        # Asked before the server adds names of its own.
        my $is_unanswered = !grep { $_ ne 'csrf_token' } keys %$sent;
        return $run->process( $dao->db, $first, $self->server_owned( $sent, $run ), $self->_by, is_unanswered => $is_unanswered );
    }

    # The run with this id, only if it belongs to $workflow. The
    # gate checks the slug, so a run of any other workflow -- admin-only, or one
    # with no roles -- would otherwise be reachable through a public slug.
    # undef either way, so callers answer 404 without confirming the run exists.
    method find_run ( $workflow, $id, $session_runs = [] ) {
        return undef if ( $id // '' ) !~ $RUN_ID;
        my ($run) = $dao->find( WorkflowRun => { id => $id, workflow_id => $workflow->id } );
        return $run && $self->may_act_on( $run, $session_runs ) ? $run : undef;
    }

    # A run answers only to whoever started it. Once it names a user -- the
    # signed-in starter, or the account it created or was seeded for partway --
    # only that user; before then, only the browser session that started it,
    # whose runs are $session_runs, a list of ids.
    # Everyone else gets the same undef as an unknown run, before anything is
    # written to it.
    method may_act_on ( $run, $session_runs = [] ) {
        my $data   = $run->data // {};
        my @owners = grep { defined && length }
          $data->{user_id}, ( ref $data->{user} eq 'HASH' ? $data->{user}{id} : () );

        if (@owners) {
            my $me = $user ? $user->{id} : undef;
            return 0 unless defined $me;
            return !grep { $_ ne $me } @owners;
        }

        return !!grep { $_ eq $run->id } @$session_runs;
    }

    # Request params are merged into a run's data verbatim, on every step, so
    # any key the server owns has to be re-derived from the request rather than
    # trusted. __tenant_slug alone selects the seller's Stripe account the
    # charge is made on, and the revenue-share rate; user_id decides whose enrollment
    # and whose charge this is, and user names the same person for the steps
    # that read the acting user off the run. All are dropped when there is
    # nothing to derive -- an absent session is not a licence to invent a user.
    # Returns $data, cleaned and stamped in place. A step must be given nothing that did not pass here.
    method server_owned ( $data, $run = undef ) {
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
        # is what decide worked out, and change_refund what complete-change asks Stripe to give back.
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
        # The base step returns what it was sent, so a posted one would speak for it. _page_note is the signed note in the form of a page (see note_sent).
        # _must_wait says that a form was sent too often; only what counts the sending sets it.
        for my $key ( keys %$data ) {
            delete $data->{$key}
                if $key =~ /\A(?:user|user_id|payment_user_id|__tenant_slug|selected_offer_version|__remote_address|stripe_account_id|tenant|change_hold|change_outcome|change_refund|change_entitlement_id|change_destination_id|change_targets|change_needs_admin|owed_payment|owed_payment_id|__driver|retry|stripe_event_id|refund_entitlement_id|refund_outcome|refund_approved|refund_declined|refund_refused|change_approved|change_declined|change_refused|decision_state|decision_run_id|booking_hold|agreed_terms_version|booking_refund|cart_lines|cart_holds|checkout_outcome|waitlist_entry_id|offered_line|checkout_requeued|subscription|setup_intent_id|payment_method_id|payment_attempts|redirect|stay|next_step|errors|field_errors|_validation_errors|template_data|step_outcome|_page_note|_must_wait)(?:\[|\z)/;
        }

        # Mojolicious fills remote_address from X-Forwarded-For only in
        # reverse-proxy mode, where the connection peer is a trusted proxy;
        # reading the header directly here would let any client rotate it.
        # render.yaml sets MOJO_REVERSE_PROXY=1 for exactly this.
        $data->{__remote_address} = $remote_address if $remote_address;

        # The platform tenant sells through the shared steps like any other, so
        # registry is stamped too; the payment step finds the seller by it.
        $data->{__tenant_slug} = $tenant if $tenant;

        $data->@{qw( user_id user )} = ( $user->{id}, {%$user} ) if $user && $user->{id};

        # Steps read the acting user off the run rather than off the request --
        # the parent drop and transfer steps take $run->data->{user} -- and a
        # run's data is written only from step RESULTS, which never carry it.
        # Seeding it here, on every request, is what puts it there, and puts
        # the value this method just derived rather than one a step echoed
        # back from a form. Nothing is written when there is no session user:
        # an absent session neither invents a user nor rewrites the run's.
        $run->update_data( $dao->db, { user => $data->{user} } )
          if $run && $data->{user};

        # Likewise the serving tenant: a step that reads the run's tenant (plan
        # authorship) gets this request's, even when no earlier step echoed it.
        $run->update_data( $dao->db, { __tenant_slug => $data->{__tenant_slug} } )
          if $run && $data->{__tenant_slug};

        return $data;
    }

    method record_signed_in_user ( $run, $step ) {
        # If the authenticated user is not yet recorded in this run's data,
        # store them now so that the account-check step can render the
        # "already logged in" branch.
        #
        # This mutates run data on a GET. It is safe: idempotent (guarded by
        # !$run->data->{user_id}), scoped to an AccountCheck step (by class, not
        # slug: in-studio-booking's is `account`), and merely records the
        # already-authenticated session user — no external effect.
        return $run unless $step && $step isa Registry::DAO::WorkflowSteps::AccountCheck;
        return $run unless $user && $user->{id} && !$run->data->{user_id};
        $run->update_data( $dao->db, { user_id => $user->{id},
            user_name => $user->{name} || '', user_email => $user->{email} || '' } );
        return $run;
    }

    # The names by which a step's page data directs the caller.
    my @DIRECTIONS = qw( _not_found _section resume_run_ids status );

    # What $step gives its page, in a hash of its own. A run holds whatever was posted to it, and most steps
    # give their page all of that, so a direction the run's data has is not taken for the step's.
    method page_data ( $step, $run, @params ) {
        my %data = ( $step->prepare_template_data( $dao->db, $run, @params ) // {} )->%*;
        delete $data{$_} for grep { exists( ( $run->data // {} )->{$_} ) } @DIRECTIONS;
        return \%data;
    }

    # The same for a page that was refused and shows what was typed: $typed takes the place of what the run has.
    method page_data_typed ( $step, $run, $typed ) {
        my %data = ( $self->page_data( $step, $run )->%*, %$typed );
        delete @data{@DIRECTIONS};
        return \%data;
    }

    # The note in the form that was sent, whose fields are $sent, or undef unless it was made for a form of this page in this run.
    method note_sent ( $run, $page, $sent ) {
        my $note = Registry::FormNote->open( $app->secrets->[0], $sent->{_page_note} ) // return undef;
        my $is_ours = $note->{run} eq $run->id && $note->{page} eq $page->{name} && ( $page->{contract}{forms} // {} )->{ $note->{form} };
        return $is_ours ? $note : undef;
    }

    # Adds to $data, the answers sent to $step from its $page, what the form did not show. Some steps take an
    # answer that was not sent for a blank one, and a page may leave out any field that is not required, so
    # each of those gets the value it has now. The form's note says what it showed: a field that it did show
    # and that was not sent was left blank. Without a note nothing is added. Call this before
    # server_owned, which drops the names that no form may send.
    method add_unshown ( $run, $step, $page, $data ) {
        my $note    = $self->note_sent( $run, $page, $data ) // return;
        my $fields  = $page->{contract}{forms}{ $note->{form} }{fields} // {};
        my %is_told = map { $_ => 1 } $note->{fields}->@*, map {/\A([^\[]+)/} keys %$data;
        my @unshown = grep { !$is_told{$_} && !( $fields->{$_} // {} )->{required} } keys %$fields or return;

        # A failure here has to end the request, because the step would erase what could not be read.
        my $now = $app->page_answers( $page, $self->page_data( $step, $run ) )->{ $note->{form} } // {};
        for my $field (@unshown) {
            my $answer = $now->{$field};
            my @texts  = map {"$_"} grep { defined && length } ref $answer eq 'ARRAY' ? @$answer : $answer;
            $data->{$field} = @texts > 1 ? \@texts : $texts[0] if @texts;
        }
        return;
    }

    # A page that found runs whose wait is over (a request moot because its booking ended) names them;
    # each is queued to find that out.
    method drive_waiting ($page_data) {
        for my $id ( @{ $page_data->{resume_run_ids} // [] } ) {
            my ($waiting) = $dao->find( WorkflowRun => { id => $id } );
            $self->drive_later( $waiting, 'decision' ) if $waiting;
        }
    }

    # Queues the run's driver (Job::ContinueWorkflowRun) to carry it on with
    # nobody present, with the attempts the Connect webhook gives it. A queue
    # that refuses is logged and put before the tenant's admins.
    method drive_later ( $run, $what = 'checkout' ) {
        # The tenant being served: the run is one of its own, whatever its data says.
        my $slug = $tenant // 'registry';
        try {
            $app->minion->enqueue( continue_workflow_run =>
                [ { tenant => $slug, run_id => $run->id } ], { attempts => 3 } );
        }
        catch ($e) {
            $app->log->error( 'Workflow: could not queue continue_workflow_run for run '
                  . $run->id . ': ' . ( $e =~ s/\s+\z//r ) );
            require Registry::DAO::Notification;
            my $detail = $what eq 'decision'
                ? 'was waiting on an admin\'s decision, which is made'
                : 'has Stripe work to finish (such as a refund)';
            Registry::DAO::Notification->alert_admins( $dao->db,
                "A $what was not carried on: finish it by hand",
                sprintf( 'Workflow run %s %s but its driver could not be queued. Continue it by hand.', $run->id, $detail ),
                { workflow_run_id => $run->id } );
        }
    }
}
