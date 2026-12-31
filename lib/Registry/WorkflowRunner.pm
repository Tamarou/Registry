# ABOUTME: Runs the steps of workflows for one person, for every caller, so that no check is in one caller and missing in another.
# ABOUTME: It knows no request, session or page address: the caller says who asks, and Registry::Controller->runner reads that off a request.
use 5.42.0;
use utf8;
use Object::Pad;

class Registry::WorkflowRunner :strict(params) {
    use Carp qw( confess croak );
    use Mojo::Promise ();
    use Registry::DAO::WorkflowStep;
    use Registry::FormNote;
    use Registry::Job::ContinueWorkflowRun;
    use Registry::MCP::Stops;
    use Registry::Service::Stripe::Error;    # for the job's _kind
    use Registry::WorkflowRunner::Result;

    field $app            :param;                 # its log and its minion
    field $dao            :param;                 # the tenant's; held, because a handle dies with its DAO
    field $tenant         :param;                 # its slug
    field $user           :param = undef;         # { id, username, name, email, user_type, role }
    field $started_by     :param = 'anonymous';
    field $remote_address :param = undef;
    field $client_id      :param = undef;         # the app that acts for the person through the connector: it is stopped before each closed step
    field %is_admitted;                           # ids of the runs that this person made here or may act on

    # An id that cannot be one names no run, and never reaches a query: there a hash would be an operator.
    my $UUID = qr/\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i;

    ADJUST { croak 'client_id is no id of an app' if defined $client_id && $client_id !~ $UUID }

    # A caller that never asked whose run it is dies, before anything is read or stored.
    method _needs_admitted ($run) {
        croak 'ask find_run or may_act_on first whether this person may act on the run' unless $is_admitted{ $run->id };
    }

    # A slip of the caller dies: a name that $method does not know, and one it needs that is missing.
    my sub check_options ( $method, $given, $needed, $optional = [] ) {
        my %known = map { $_ => 1 } @$needed, @$optional;
        croak "$method has no option $_" for grep { !$known{$_} } sort keys %$given;
        croak "$method needs $_" for grep { !exists $given->{$_} } @$needed;
        return;
    }

    # Who the record of processed steps (Registry::DAO::WorkflowRunStep) says did it: a visitor is nobody.
    method _by () { return { person => $user ? $user->{id} : undef, client => $client_id } }

    # Why an app may not take $step, or undef when it may. For the browser every step is open.
    method _stop ( $run, $step ) {
        return defined $client_id ? Registry::MCP::Stops->reason( $dao->db, $run->workflow( $dao->db ), $step, $run ) : undef;
    }

    # The Result when $stop keeps an app from $step, which was given nothing.
    method _stopped ( $run, $step, $stop ) { return $self->_result( $run, 'stopped', {}, step => $step, stop => $stop ) }

    # Makes a run of $workflow, which waits at its first step. With continuation_id, that run waits until this one is
    # finished. Nobody owns the run of a visitor, so the caller notes whose it is, and then calls begin.
    method create_run ( $workflow, $opt = {} ) {
        confess 'Missing workflow parameter' unless $workflow;
        check_options( create_run => $opt, [], ['continuation_id'] );

        # Asked first, because a run is metered.
        $workflow->first_step( $dao->db ) or confess "Workflow ${\ $workflow->slug} has no first step";

        # The person whose own right may admit the run; not the user_id column, which is a key into
        # this schema's users (see WorkflowRun->create).
        my $run = $workflow->new_run( $dao->db, { %$opt, started_by => $started_by, runner_user_id => $user ? $user->{id} : undef } );
        $is_admitted{ $run->id } = 1;
        return $run;
    }

    # Processes the first step of a run that create_run made, with { sent => \%params, is_form => $bool }.
    # Only a form was checked for its token. A link may come from anyone, so of what it carries the step gets nothing
    # but the names it says a link may carry. Nor is a step that is a page and nothing more given a form here,
    # where nobody waits for the promise it may answer with. Gives a Result or a promise of one. No step is passed
    # over, and no job is queued. Only an app's run is closed on its last page here too (_pass_over).
    method begin ( $run, $opt ) {
        check_options( begin => $opt, [qw( sent is_form )] );
        $self->_needs_admitted($run);
        croak 'begin is for a run that has not begun' if $run->latest_step( $dao->db );
        my $first = $run->workflow( $dao->db )->first_step( $dao->db );
        if ( my $stop = $self->_stop( $run, $first ) ) { return $self->_stopped( $run, $first, $stop ) }
        my $sent  = { $opt->{sent}->%* };
        $sent = { map { exists $sent->{$_} ? ( $_ => $sent->{$_} ) : () } $first->link_may_carry }
            if !$opt->{is_form} || ( $first->can('page_only') && $first->page_only );

        # Asked before the server adds names of its own.
        my $is_unanswered = !grep { $_ ne 'csrf_token' } keys %$sent;
        my $given = $run->process( $dao->db, $first, $self->_ready( $run, $first, $sent ), $self->_by, is_unanswered => $is_unanswered );
        return $self->_once_given( $given, sub ($settled) {
            my $outcome = $run->last_outcome;
            my %after   = defined $client_id && $outcome eq 'moved' ? $self->_pass_over( $run, only_last => 1 ) : ();
            return $self->_result( $run, $outcome, $settled, %after );
        } );
    }

    # Gives $answers to $step, which the person was asked, or undef when what they were sent for is no step of the
    # workflow. "page", which has to be given, is the theme's page that the form came from, or undef for an .ep page:
    # what it did not show is kept (add_unshown). is_return says that the person comes back from paying, which may be
    # after the run moved on. Then queues what has to follow and passes over the steps that have nothing to ask.
    # Gives a Result or a promise of one, which is rejected with what the step died of. $answers stays as it is.
    method submit ( $run, $step, $answers, $opt = {} ) {
        check_options( submit => $opt, ['page'], ['is_return'] );
        $self->_needs_admitted($run);
        my $is_return = $opt->{is_return} && $step && $step->can('handle_payment_callback');
        my $not_taken = $is_return ? undef : $self->_not_taken( $run, $step, $opt->{is_return} );
        return $self->_result( $run, 'stayed', {}, not_taken => $not_taken ) if $not_taken;

        # Before anything is stored: _ready writes the person into the run.
        if ( my $stop = $self->_stop( $run, $step ) ) { return $self->_stopped( $run, $step, $stop ) }

        # In this order: the note says what to add, and then goes with the names that no form may send.
        my $data = {%$answers};
        $self->add_unshown( $run, $step, $opt->{page}, $data ) if $opt->{page};
        my $given = $run->process( $dao->db, $step, $self->_ready( $run, $step, $data ), $self->_by );
        return $self->_once_given( $given, sub ($settled) { $self->_go_on( $run, $step, $settled ) } );
    }

    # Gives $answers to the earlier step $slug again, when $at, where the run waits, allows it (revises). The run stays
    # there. "page" is as submit has it. Gives a Result.
    method revise ( $run, $at, $slug, $answers, $opt = {} ) {
        check_options( revise => $opt, ['page'] );
        $self->_needs_admitted($run);
        my $db        = $dao->db;
        my $elsewhere = sub { $self->_result( $run, 'stayed', {}, not_taken => 'elsewhere' ) };
        return $elsewhere->() unless $at->can('revises') && grep { $_ eq $slug } $at->revises($run);

        my $step = Registry::DAO::WorkflowStep->find( $db, { workflow_id => $run->workflow_id, slug => $slug } );
        if ( my $stop = $self->_stop( $run, $step ) ) { return $self->_stopped( $run, $step, $stop ) }
        my $data = {%$answers};
        $self->add_unshown( $run, $step, $opt->{page}, $data ) if $opt->{page};
        my $refused = $run->revise( $db, $at, $slug, $self->_ready( $run, $step, $data ), $self->_by );

        # Without an outcome the run had moved on in the meantime, and nothing was processed.
        my $outcome = $run->last_outcome // return $elsewhere->();

        # Read again, because what the step wrote before it refused was undone.
        ($run) = $dao->find( WorkflowRun => { id => $run->id } ) if $refused;
        return $self->_result( $run, $outcome, $refused // {} );
    }

    # What $step gets of $sent: without the names that only the server sets, and with those that it does. A step may
    # limit how often all people of a tenant press what its form asks for. Whether they must wait, only the server says.
    method _ready ( $run, $step, $sent ) {
        my $data = $self->server_owned( $sent, $run );
        if ( my $most = $step->can('most_in_a_minute') && $step->most_in_a_minute($data) ) {
            $data->{_must_wait} = 1 if $app->rate_limiter->seconds_to_wait( join( ':', 'step', $tenant // 'registry', $step->slug ), $most );
        }
        return $data;
    }

    # Steps that talk to Stripe give a promise, and the others what came of them.
    method _once_given ( $given, $code ) { return $given isa Mojo::Promise ? $given->then($code) : $code->($given) }

    # Whether a person may still answer $step again, which comes before $at, where the run waits: nothing but answers was
    # kept since. The run then goes on from $step, through the steps after it, which may depend on what is changed.
    # Where $at says itself what may still be changed (revises), that alone counts.
    method may_go_back ( $at, $step ) {
        return 0 if $at->can('revises');
        my @since = $step->steps_before( $dao->db, $at );
        return @since && !grep { !$_->only_keeps_answers } @since;
    }

    # Why answers to $step are given to no step, as Registry::WorkflowRunner::Result->not_taken has it, or undef when the
    # run takes them: it waits for them, or a person goes back (may_go_back), which neither an app nor a return from paying does.
    method _not_taken ( $run, $step, $is_return = 0 ) {
        my $db      = $dao->db;
        my $last    = $run->completed($db) && $run->latest_step($db);
        my $at      = $last || $run->next_step($db) || die 'No step found';
        my $is_here = $step && $step->id eq $at->id;

        # An earlier form of a run whose last page says what was done, such as a booking that was made while its
        # person waited, still leads there.
        return 'over' if $last && ( $is_here || !$last->only_tells($db) );
        return undef if $is_here;
        return 'another_choice' if $step && $step->is_list;
        return 'saved_before' if ( $last || $run->rests($db) ) && $run->workflow($db)->first_step($db)->is_list;
        return undef if $step && !$last && !$is_return && !defined $client_id && $self->may_go_back( $at, $step );
        return 'elsewhere';
    }

    # What follows once $step gave $given: the jobs, and the steps that have nothing to ask.
    method _go_on ( $run, $step, $given ) {
        my $outcome = $run->last_outcome;

        # A step that could not finish its Stripe work (a refund that failed)
        # asks to be retried; nobody may come back, so the run's driver does.
        $self->drive_later($run) if $given->{retry};

        # A step that settled what another run was waiting on (an admin's decision)
        # names it; its driver queues now that the step has committed.
        if ( $step->can('parked_run') && ( my $parked = $step->parked_run($given) ) ) {
            my ($waiting) = $dao->find( WorkflowRun => { id => $parked } );
            $self->drive_later( $waiting, 'decision' ) if $waiting;
        }

        # An app that is refused goes no further, also when the step lets the run move on: a stop would hide the refusal.
        my $is_held = ( defined $client_id && $outcome eq 'refused' ) || grep { $given->{$_} } qw( _validation_errors errors redirect stay );
        my %after   = $is_held ? () : $self->_pass_over($run);
        return $self->_result( $run, $outcome, $given, %after );
    }

    # What an app is told of a step that died after the answers before it were saved.
    my $NOT_CARRIED_OUT = 'The next step could not be carried out now. Your answers were saved.';

    # A step with nothing to ask this run (a change's pay step on a zero
    # fee) is processed rather than shown; one that refuses is shown. Gives what the Result has to say of it, which for
    # the browser is nothing: there a step that dies ends the request. An app is stopped before a closed step, and is
    # told of one that refused or died (not_passed), because the answers before it are saved. Its run is also taken past
    # the last page, which nobody answers: with only_last => 1 past nothing else.
    method _pass_over ( $run, %opt ) {
        my $db     = $dao->db;
        my $is_app = defined $client_id;
        my $next;
        try {
            while ( !$run->completed($db) ) {
                $next = $run->next_step($db) or last;
                if ( my $stop = $self->_stop( $run, $next ) ) { return ( kind => 'stopped', stop => $stop ) }
                last unless $is_app && $run->rests($db)
                    || !$opt{only_last} && $next->can('nothing_to_ask') && $next->nothing_to_ask( $db, $run );
                my $passed = $run->process( $db, $next, {}, $self->_by );
                # Not waited on here: Stripe work in flight (a promise, such as a
                # refund) that fails, or a step asking to be retried, is finished
                # by the run's driver, which re-enters the step; its work is keyed.
                # Queued only then, so a driver never races work that succeeds.
                if ( $passed isa Mojo::Promise ) {
                    $passed->then(
                        sub ($settled) { $self->drive_later($run) if ref $settled eq 'HASH' && $settled->{retry} },
                        sub (@)        { $self->drive_later($run) },
                    );
                }
                elsif ( ref $passed eq 'HASH' && $passed->{retry} ) { $self->drive_later($run) }
                next unless ref $passed ne 'HASH' || grep { $passed->{$_} } qw( _validation_errors errors stay redirect );
                last unless $is_app && ref $passed eq 'HASH' && $run->last_outcome eq 'refused';
                my $refused = Registry::WorkflowRunner::Result->new( kind => 'refused', run => $run, given => $passed );
                return ( not_passed => { step => $next->slug, errors => [ $refused->errors ] } );
            }
        }
        catch ($e) {
            my $state = $db->dbh->state;
            die $e unless $is_app;
            my $slug = $next ? $next->slug : undef;
            $app->log->error( sprintf 'Workflow: step %s of run %s died after the answers before it were saved: %s',
                $slug // '(unknown)', $run->id, Registry::Job::ContinueWorkflowRun::_kind( $e, $state ) );
            return ( not_passed => { step => $slug, errors => [$NOT_CARRIED_OUT] } );
        }
        return;
    }

    # What a step returns for its caller. A step that moved the run on gives all the run's data besides, which is not
    # for whoever only wants to know what came of it.
    my @FOR_CALLER = qw( _validation_errors errors field_errors typed redirect stay template_data registry_says );

    # The Result for $run, whose step ended with $outcome, as the record has it, and gave $given. %more adds to it or takes
    # the place of what it says.
    method _result ( $run, $outcome, $given, %more ) {
        my $db   = $dao->db;
        my %told = map { exists $given->{$_} ? ( $_ => $given->{$_} ) : () } @FOR_CALLER;
        my $is_over = $run->completed($db);

        my $parent;
        if ( $is_over && $run->has_continuation ) {
            my ($waited) = $run->continuation($db);

            # A workflow of a single step, such as the tenant storefront, has no next one.
            $parent = { workflow => $waited->workflow($db), run => $waited, step => scalar( $waited->next_step($db) || $waited->latest_step($db) ) };
        }

        return Registry::WorkflowRunner::Result->new(
            kind   => $outcome eq 'refused' ? 'refused' : $told{redirect} ? 'redirected' : $is_over && !$told{stay} ? 'finished' : $outcome,
            run    => $run,
            step   => $is_over ? undef : scalar( $run->next_step($db) ),
            given  => \%told,
            parent => $parent,
            %more,
        );
    }

    # The run with this id, only if it belongs to $workflow. The
    # gate checks the slug, so a run of any other workflow -- admin-only, or one
    # with no roles -- would otherwise be reachable through a public slug.
    # undef either way, so callers answer 404 without confirming the run exists.
    method find_run ( $workflow, $id, $session_runs = [] ) {
        return undef if ( $id // '' ) !~ $UUID;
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
            return $is_admitted{ $run->id } = 0 unless defined $me;
            return $is_admitted{ $run->id } = !grep { $_ ne $me } @owners;
        }

        return $is_admitted{ $run->id } = !!grep { $_ eq $run->id } @$session_runs;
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
        # is what decide worked out, and change_refund and change_resettle what complete-change asks of Stripe.
        # change_needs_admin marks a paid change an admin must settle; change_again says why a change is chosen again.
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
        # taken_back says which offer was taken back, and offer_to_take_back which is; only the steps of offer-withdrawal write them.
        # redirect, stay, next_step, errors, field_errors, _validation_errors and template_data are what a step
        # returns to say where the run goes and what is shown, step_outcome how it ended (WorkflowRun->process), and
        # registry_says what an app is told in Registry's own words.
        # The base step returns what it was sent, so a posted one would speak for it. _page_note is the signed note in the form of a page (see note_sent).
        # _must_wait says that a form was sent too often; only what counts the sending sets it.
        for my $key ( keys %$data ) {
            delete $data->{$key}
                if $key =~ /\A(?:user|user_id|payment_user_id|__tenant_slug|selected_offer_version|__remote_address|stripe_account_id|tenant|change_hold|change_outcome|change_refund|change_resettle|change_entitlement_id|change_destination_id|change_targets|change_again|change_needs_admin|owed_payment|owed_payment_id|__driver|retry|stripe_event_id|refund_entitlement_id|refund_outcome|refund_approved|refund_declined|refund_refused|change_approved|change_declined|change_refused|decision_state|decision_run_id|booking_hold|agreed_terms_version|booking_refund|cart_lines|cart_holds|checkout_outcome|waitlist_entry_id|offered_line|checkout_requeued|subscription|setup_intent_id|payment_method_id|payment_attempts|taken_back|offer_to_take_back|redirect|stay|next_step|errors|field_errors|_validation_errors|template_data|step_outcome|registry_says|_page_note|_must_wait)(?:\[|\z)/;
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
    # nobody present; one job waits per run. The job of an app stops where the app does. A queue
    # that refuses is logged and put before the tenant's admins.
    method drive_later ( $run, $what = 'checkout' ) {
        # The tenant being served: the run is one of its own, whatever its data says.
        my $slug = $tenant // 'registry';
        try {
            Registry::Job::ContinueWorkflowRun->enqueue( $app->minion, $slug, $run->id, now => $what eq 'decision', client_id => $client_id );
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
