use 5.42.0;
use Object::Pad;

class Registry::DAO::WorkflowRun :isa(Registry::DAO::Object) {
    use Mojo::JSON    qw(to_json);
    use Mojo::Promise ();
    use Mojo::Util    qw( scope_guard );
    use Carp          qw( croak );
    use Registry::DAO::Entitlement;
    use Registry::DAO::MeteringEvent;
    use Registry::DAO::Workflow;
    use Registry::DAO::WorkflowRunStep;

    # What a refused start says, and what the gate shows (Registry.pm).
    our $REFUSAL = 'This workflow is not included in your plan.';

    field $id :param      = 0;
    field $user_id :param = 0;
    field $workflow_id :param :reader;
    field $latest_step_id :param  = undef;
    field $continuation_id :param :reader = undef;

    # This is our reference implementation for JSONB handling
    field $data :param //= {};
    field $created_at :param :reader;

    # How the step that this object processed last ended, as its row says, or undef when no step was processed or it is
    # not done yet.
    field $last_outcome :reader = undef;

    sub table { 'workflow_runs' }

    # Every run is a metered use of its author's run:<slug> (ADR 004): admitted only when Workflow->can_run
    # finds a live right for the runner (this schema's tenant, and the person in $data->{runner_user_id},
    # which is not a column: workflow_runs.user_id is a key into this schema's users, which an operator
    # acting as the studio is not in), and recorded against the right it matched, labelled with the
    # workflow, its provenance and who started it (staff, parent, operator or anonymous). started_by is not
    # a column; runs no request starts are anonymous (jobs such as AttendanceCheck) or system (webhooks).
    # Two starts at the last allowance unit must admit one: the check and the record sit under advisory
    # locks on the runner's tenant and, when there is one, person, each with the slug. Whichever right
    # can_run matches belongs to one of those two holders, so the matched right never needs re-locking.
    # A run the server starts in reaction to Stripe or an internal event passes system => 1: it always
    # proceeds, is labelled started_by system and is metered against the instance's right with no audience
    # restriction (or none: reason no_entitlement). No request reaches this: the controller strips the key,
    # and started_by 'system' is not accepted.
    sub create ( $class, $db, $data ) {
        $db = $db->db if $db isa Registry::DAO;
        my $system     = delete $data->{system};
        my $started_by = delete $data->{started_by} // 'anonymous';
        croak "started_by must be staff, parent, operator or anonymous, not '$started_by'"
            unless grep { $_ eq $started_by } qw( staff parent operator anonymous );
        my $person = delete $data->{runner_user_id};
        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;

        my $workflow = Registry::DAO::Workflow->find( $db, { id => $data->{workflow_id} } )
            or croak "no workflow $data->{workflow_id}";
        my $tenant = $db->query('SELECT id FROM registry.tenants WHERE slug = current_schema()')->array
            // croak 'no tenant has the current schema as its slug';
        my $slug = $workflow->slug;
        Registry::DAO::MeteringEvent->lock_for( $db, "can_run:tenant:$tenant->[0]:$slug" );
        Registry::DAO::MeteringEvent->lock_for( $db, "can_run:user:$person:$slug" ) if $person;
        my ( $right, $schema ) = Registry::DAO::Workflow->can_run( $db, $workflow,
            { tenant_id => $tenant->[0], user_id => $person, ( $system ? ( system => 1 ) : () ),
              started_by => $started_by } );
        Registry::DAO::WorkflowRun::NotIncluded->throw($REFUSAL) unless $right || $system;
        $schema = $workflow->authored_by unless $right;
        $started_by = 'system' if $system;

        # Handle JSON fields like data
        for my $field (qw(data)) {
            next unless exists $data->{$field};
            $data->{$field} = { -json => $data->{$field} };
        }

        my $run = $class->SUPER::create( $db, $data );
        Registry::DAO::MeteringEvent->record( $db, {
            meter_key      => 'workflow_runs',
            resource       => "run:$slug",
            source_kind    => 'workflow_run',
            source_id      => $run->id,
            ( $right ? ( entitlement_id => $right->id ) : () ),
            labels         => { workflow => $slug, provenance => $schema, started_by => $started_by },
        }, schema => $schema, ( $right ? () : ( unattributed => 1 ) ) );
        $tx->commit if $tx;
        return $run;
    }

    # A run of $workflow with this data that is in no table, for a page that is only read. Its id is that of no row, so
    # update_data croaks.
    sub unsaved ( $class, $workflow, $data = {} ) {
        return $class->new( id => '00000000-0000-0000-0000-000000000000', workflow_id => $workflow->id, data => $data, created_at => undef );
    }

    method id()   { $id }
    method data() { 
        # Handle JSON parsing - data might be a JSON string from database
        if (defined $data && !ref $data) {
            # It's a JSON string, parse it
            use Mojo::JSON qw(from_json);
            return from_json($data);
        }
        return $data || {};
    }

    method workflow ($db) {
        Registry::DAO::Workflow->find( $db, { id => $workflow_id } );
    }

    method completed ($db) {
        return 0 unless $latest_step_id;
        my $latest = $self->latest_step($db) or return 0;
        my ($workflow) = $self->workflow($db);
        my $last = $workflow->last_step($db) or return 0;
        $latest->slug eq $last->slug;
    }

    # Whether the address of the workflow goes on with this run, for whoever has it in their session.
    # A finished run is over, also while its last page, which nobody answers, is the one that is shown.
    # A run that began with a choice from a list goes on at its own address only.
    method resumable ($db) {
        return 1 unless $latest_step_id;
        return 0 if $self->completed($db) || $self->rests($db);
        my $first = $self->workflow($db)->first_step($db);
        return $first && $first->is_list ? 0 : 1;
    }

    # Whether everything is answered, and only the last page, which nobody answers, is left.
    method rests ($db) {
        my $next = $latest_step_id && $self->next_step($db);
        return $next && $next->only_tells($db) ? 1 : 0;
    }

    # The runs of the person with this id, by what the data of a run says. user_id is empty, because an operator who acts
    # for a tenant is not among its users. A run that also names somebody else as its user_id is nobody's. The first
    # condition has an index.
    my $OF_PERSON = q{r.data->'user'->>'id' = ? AND COALESCE( NULLIF( r.data->>'user_id', '' ), r.data->'user'->>'id' ) = r.data->'user'->>'id'};

    # The runs that this person can go on with, begun in the browser or by an app, the newest $limit, newest first. Not
    # those that are over or rest on their last page, those of a workflow of one step, and those that nobody answered,
    # which opening a page in the browser makes. One that an app began counts at once. %opt may have:
    #   among   given the ids of the workflows that they have runs of, a list, it gives those that count. The limit is of
    #           the runs of these, so that newer ones of others hide none
    #   failed  is told of a run at a place that cannot be read, and why. The others are still found. Without it that dies
    sub unfinished_for ( $class, $db, $person_id, $limit = 20, %opt ) {
        my ( $among, $failed ) = delete @opt{qw( among failed )};
        croak "unfinished_for has no option $_" for sort keys %opt;
        croak 'unfinished_for needs the id of a person' if ref $person_id || !length( $person_id // '' );
        croak "limit must be a whole number above 0, not '@{[ $limit // '' ]}'" unless ( $limit // '' ) =~ /\A[1-9][0-9]*\z/;
        $db = $db->db if $db isa Registry::DAO;

        # Whether a run is over or rests depends on where it stands alone, so one run of each place is asked: a person
        # may have thousands of runs, and there are only as many places as steps.
        my @places = $db->query( "SELECT DISTINCT ON (workflow_id, latest_step_id) id, workflow_id, latest_step_id, created_at FROM workflow_runs r WHERE $OF_PERSON",
            $person_id )->hashes->map( sub { $class->new( $_->%* ) } )->each;
        if ($among) {
            my %is_there = map { $_->workflow_id => 1 } @places;
            my %counts   = map { $_ => 1 } $among->( sort keys %is_there );
            @places = grep { $counts{ $_->workflow_id } } @places;
        }
        my ( @workflows, @steps );
        for my $run (@places) {
            try {
                my $next = $run->next_step($db);
                next if !$next || $run->rests($db);    # it is over, or rests
                if ( my $at = $run->latest_step($db) ) { push @steps, $at->id }
                elsif ( $next->next_step($db) ) { push @workflows, $run->workflow_id }
            }
            catch ($e) {
                die $e if !$failed;
                $failed->( $run, $e );
            }
        }
        return [ $db->query( <<~"SQL", $person_id, \@steps, \@workflows, $limit )->expand->hashes->map( sub { $class->new( $_->%* ) } )->each ];
            SELECT r.* FROM workflow_runs r
             WHERE $OF_PERSON
               AND ( r.latest_step_id = ANY(?::uuid[])
                     OR r.latest_step_id IS NULL AND r.workflow_id = ANY(?::uuid[])
                        AND EXISTS ( SELECT 1 FROM workflow_run_steps d WHERE d.run_id = r.id AND d.client_id IS NOT NULL ) )
             ORDER BY r.created_at DESC, r.id
             LIMIT ?
            SQL
    }

    method latest_step ($db) {
        Registry::DAO::WorkflowStep->find( $db, { id => $latest_step_id } );
    }

    method update_data ( $db, $new_data ||= {} ) {
        croak "new data must be a hashref" unless ref $new_data eq 'HASH';
        $db = $db->db if $db isa Registry::DAO;

        # Atomic merge at the database level using PostgreSQL jsonb concatenation.
        # This avoids the read-modify-write race where two concurrent requests
        # could each read the same initial state, merge independently, and the
        # second write would overwrite the first merge.
        my $result = $db->query(
            'UPDATE workflow_runs SET data = COALESCE(data, \'{}\'::jsonb) || ?::jsonb WHERE id = ? RETURNING data',
            to_json($new_data), $id
        )->expand->hash;

        croak "WorkflowRun id=$id not found during update_data" unless $result;

        # Update the in-memory field with the authoritative merged result
        $data = $result->{data};
    }

    # Keys returned by workflow steps that are control-flow signals, not
    # persistent domain data. These are stripped before merging into the
    # run's JSONB data column to prevent transient metadata from polluting
    # the workflow state. An agreement (terms_accepted) counts for the step it was sent to and no other.
    my @TRANSIENT_KEYS = qw(
        next_step errors field_errors data template_data _validation_errors stay redirect
        retry retry_count retry_delay retry_exceeded should_retry step_outcome terms_accepted registry_says
    );

    # How $step says that it ended, refused or stayed, or undef when what it gave says neither: with step_outcome, or
    # with errors, also those that it shows on its own page. docs/architecture/workflows.md has the whole order.
    my sub outcome_said ( $step, $result ) {
        if ( defined( my $said = $result->{step_outcome} ) ) {
            croak sprintf 'step %s: step_outcome is refused or stayed, and nothing else', $step->slug unless $said =~ /\A(?:refused|stayed)\z/;
            return $said;
        }
        return 'refused' if $result->{errors} || $result->{_validation_errors};
        my $shown = ref $result->{template_data} eq 'HASH' ? $result->{template_data}{errors} : undef;
        return 'refused' if ref $shown eq 'ARRAY' ? @$shown : $shown;
        return undef;
    }

    # Adds the row of a step that was processed. $by is who did it, as WorkflowRunStep->record takes it.
    method _record ( $db, $step, $outcome, $by ) {
        $last_outcome = $outcome;
        Registry::DAO::WorkflowRunStep->record( $db, { run_id => $id, step => $step->slug, outcome => $outcome, by => $by } );
        return;
    }

    # The same for a row with which nothing is saved. When it cannot be written, that is only logged, because what the step
    # said is what counts. In a transaction of the caller it dies: nothing more can be saved there.
    method _record_alone ( $db, $step, $outcome, $by ) {
        try { $self->_record( $db, $step, $outcome, $by ) }
        catch ($e) {
            die $e unless $db->dbh->{AutoCommit};
            warn sprintf "could not record step %s of workflow run %s as %s: %s\n", $step->slug, $id, $outcome, $e =~ s/\s+\z//r;
        }
        return;
    }

    # The same for one that died. Call it once the step's own transaction is gone. In a transaction of the caller there is
    # nothing to write: it ends with the step's error.
    method _record_failed ( $db, $step, $by ) {
        $self->_record_alone( $db, $step, 'failed', $by ) if $db->dbh->{AutoCommit};
        return;
    }

    # Commits what a step gave, in $tx unless that is the caller's, with its row: both or neither. Only the row of a
    # refusal comes after, so that the person is told why also when it cannot be written.
    method _commit_with_row ( $db, $tx, $step, $outcome, $by ) {
        my $is_refused = $outcome eq 'refused';
        $self->_record( $db, $step, $outcome, $by ) unless $is_refused;
        $tx->commit if $tx;
        $self->_record_alone( $db, $step, $outcome, $by ) if $is_refused;
        return;
    }

    # Runs $step on $new_data and saves what it gives. $by is who does it, { person, client, job }, each optional: a
    # visitor who is not signed in is none of them. is_unanswered => 1 says that this is a start with which nobody sent
    # anything: what the step then misses is no refusal, and is recorded as stayed.
    method process ( $db, $step, $new_data = {}, $by = {}, %opt ) {
        my $is_unanswered = delete $opt{is_unanswered};
        croak "process has no option $_" for sort keys %opt;
        unless ( $step isa Registry::DAO::WorkflowStep ) {
            $step = Registry::DAO::WorkflowStep->find( $db, { slug => $step } );
        }

        $db = $db->db if $db isa Registry::DAO;
        undef $last_outcome;

        # Where the run stood when this object last read it: the step's result moves the run on only from there. A request
        # that read it before another one, or the run's driver, moved it, or whose step settles after that, leaves it there.
        my $from = $latest_step_id;

        # A step that says so (a pay step's late return on a run that ended refused) may merge its data
        # but never moves a finished run's pointer back from its last step. Other steps may: answering an
        # earlier step again rewinds a run, as it always has.
        if ( defined $from && $step->can('keeps_finished_run') && $step->keeps_finished_run($self) ) {
            my $last = $self->workflow($db)->last_step($db);
            $from = '00000000-0000-0000-0000-000000000000' if $last && $from eq $last->id && $step->id ne $from;
        }

        my $step_result;
        try {
            $step_result = $step->process( $db, $new_data, $self );
            return $self->_persist_step_result( $db, $step, $step_result, $from, $by, $is_unanswered ) unless $step_result isa Mojo::Promise;
        }
        catch ($e) {
            $self->_record_failed( $db, $step, $by );
            die $e;
        }

        # A step that performs network I/O (the payment step talking to Stripe)
        # returns a promise instead of a hashref, because blocking inside the
        # daemon's event loop never settles. Persisting its outcome has to wait
        # for it; every other step is unaffected and stays synchronous.
        return $step_result->then( sub ($resolved) {
            $self->_persist_step_result( $db, $step, $resolved, $from, $by, $is_unanswered );
        })->catch( sub (@why) {
            $self->_record_failed( $db, $step, $by );
            return Mojo::Promise->reject(@why);
        });
    }

    # Answers the earlier step $slug again and saves what it gives, leaving the run at $at, the step
    # it stands on. Only a step $at->revises names is saved, and only while the run is still there: a
    # request at the same moment may have moved it on. Returns what the step gave when it refuses. $by is as process has it.
    method revise ( $db, $at, $slug, $new_data, $by = {} ) {
        $db = $db->db if $db isa Registry::DAO;
        undef $last_outcome;
        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;
        # The empty merge takes the run's row lock and re-reads its data.
        $self->update_data( $db, {} );
        my $latest = $db->select( 'workflow_runs', 'latest_step_id', { id => $id } )->array->[0];
        return unless ( $latest // '' ) eq ( $latest_step_id // '' ) && grep { $_ eq $slug } $at->revises($self);

        my $step = Registry::DAO::WorkflowStep->find( $db, { workflow_id => $workflow_id, slug => $slug } )
            // croak "no step $slug in this run's workflow";
        my ( $result, $said );
        try {
            $result = $step->process( $db, $new_data, $self );
            $said   = outcome_said( $step, $result );
            unless ( $result->{_validation_errors} || $result->{errors} ) {
                delete $result->@{@TRANSIENT_KEYS};
                $self->update_data( $db, $result );
                $self->_commit_with_row( $db, $tx, $step, $said // 'stayed', $by );
                return;
            }
        }
        catch ($e) {
            undef $tx;
            $self->_record_failed( $db, $step, $by );
            die $e;
        }

        # What the step wrote before it refused is undone, and that it refused is not.
        undef $tx;
        $self->_record_alone( $db, $step, $said, $by );
        return $result;
    }

    method _persist_step_result ( $db, $step, $step_result, $from, $by, $is_unanswered ) {
        my $said = outcome_said( $step, $step_result );
        $said = 'stayed' if $said && $is_unanswered;

        # Don't persist validation errors or advance the step pointer on
        # failure. The controller inspects these keys and redirects; the
        # user retries the same step.
        if ($step_result->{_validation_errors} || $step_result->{errors}) {
            $self->_record_alone( $db, $step, $said, $by );
            return $step_result;
        }

        # Handle stay: persist any domain data but do NOT advance the step
        # pointer. Return the step result so the controller can detect stay.
        # Detect both explicit `stay => 1`, a redirect signal (step requests an
        # external redirect without advancing the workflow pointer), and the older
        # convention of returning `next_step => $self->id` (step wants to
        # re-render itself). A step that asks to be tried again (retry) stays
        # too, or the run would go on without what is left of its work.
        my $wants_stay = $step_result->{stay}
            || $step_result->{retry}
            || $step_result->{redirect}
            || (defined $step_result->{next_step} && $step_result->{next_step} eq $step->id);

        # Strip transient control-flow keys so only domain data is persisted.
        my %to_persist = %$step_result;
        delete @to_persist{@TRANSIENT_KEYS};

        # What the step gave and its row are saved together or not at all.
        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;

        if ($wants_stay) {
            # Merge data without advancing latest_step_id
            my $result;
            if (%to_persist) {
                $result = $db->query(
                    'UPDATE workflow_runs SET data = COALESCE(data, \'{}\'::jsonb) || ?::jsonb WHERE id = ? RETURNING data',
                    to_json(\%to_persist), $id
                )->expand->hash;
                croak "WorkflowRun id=$id not found during stay" unless $result;
            }
            $self->_commit_with_row( $db, $tx, $step, $said // 'stayed', $by );
            $data = $result->{data} if $result;

            # Return stay signal plus template_data so the controller can
            # render the step directly with the step's output data.
            # Steps using the older next_step convention return rendering
            # data under 'data'; the controller expects 'template_data'.
            my %stay_result = ( stay => 1 );
            $stay_result{redirect} = $step_result->{redirect}
                if $step_result->{redirect};
            $stay_result{template_data} = $step_result->{template_data}
                                       || $step_result->{data}
                if ($step_result->{template_data} || $step_result->{data});
            $stay_result{errors} = $step_result->{errors}
                if $step_result->{errors};
            # Sentences of Registry's own about what the page shows from template_data, for a caller that has no page.
            $stay_result{registry_says} = $step_result->{registry_says}
                if $step_result->{registry_says};
            # Whoever called sees to it: the driver's attempt fails, the controller queues a driver.
            $stay_result{retry} = $step_result->{retry}
                if $step_result->{retry};
            return \%stay_result;
        }

        # Atomic merge of step data + advance latest_step_id in a single query.
        # Avoids the race where a crash between two separate UPDATEs could leave
        # data updated but latest_step_id stale. The pointer moves only from
        # where this object last read the run to stand ($from); moved since by
        # another process, it is left where that left it.
        my $result = $db->query( q{
            UPDATE workflow_runs SET data = COALESCE(data, '{}'::jsonb) || ?::jsonb,
                   latest_step_id = CASE WHEN latest_step_id IS NOT DISTINCT FROM ?::uuid THEN ?::uuid
                                         ELSE latest_step_id END
             WHERE id = ? RETURNING data, latest_step_id
        }, to_json(\%to_persist), $from, $step->id, $id )->expand->hash;

        croak "WorkflowRun id=$id not found during process" unless $result;

        $self->_commit_with_row( $db, $tx, $step, $said // ( $result->{latest_step_id} eq $step->id ? 'moved' : 'stayed' ), $by );

        $data = $result->{data};
        $latest_step_id = $result->{latest_step_id};

        return $data;
    }

    method first_step ($db) {
        return $self->workflow($db)->first_step($db) unless $latest_step_id;
        Registry::DAO::WorkflowStep->find(
            $db,
            {
                workflow_id => $workflow_id,
                depends_on  => $latest_step_id,
            }
        ) // $self->workflow($db)->first_step($db);
    }

    method next_step ($db) {
        return $self->first_step($db) unless $latest_step_id;
        Registry::DAO::WorkflowStep->find(
            $db,
            {
                workflow_id => $workflow_id,
                depends_on  => $latest_step_id,
            }
        );
    }

    # Whether $step was processed in the last ten seconds, so that its form comes from a double click and not from somebody
    # who went back and changed it. shortcut: whoever does that within ten seconds is not told; compare the answers if it matters.
    method has_just_processed ( $db, $step ) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->query( q{SELECT 1 FROM workflow_run_steps WHERE run_id = ? AND step = ? AND processed_at > now() - interval '10 seconds' LIMIT 1},
            $id, $step->slug )->rows;
    }

    # Lets the run wait for step $slug again, which it has passed. False, and nothing is changed, when the run has moved
    # since it was read.
    method go_back_to ( $db, $slug ) {
        my $row = $db->query( q{UPDATE workflow_runs r SET latest_step_id = s.depends_on FROM workflow_steps s
                                 WHERE r.id = ? AND s.workflow_id = r.workflow_id AND s.slug = ? AND r.latest_step_id = ?
                                RETURNING r.latest_step_id}, $id, $slug, $latest_step_id )->array or return 0;
        $latest_step_id = $row->[0];
        return 1;
    }

    # One driver per run (Job::ContinueWorkflowRun): a session-level advisory
    # lock keyed on the run id, waited for, and held until release_driver_lock.
    my $DRIVER_LOCK = q{SELECT %s(hashtextextended('workflow_run:' || ?, 0))};

    sub take_driver_lock ( $class, $db, $run_id ) {
        $db->query( sprintf( $DRIVER_LOCK, 'pg_advisory_lock' ), $run_id );
    }

    # The same lock until the transaction ends, or false while a driver holds it.
    sub try_driver_lock ( $class, $db, $run_id ) {
        return $db->query( sprintf( $DRIVER_LOCK, 'pg_try_advisory_xact_lock' ), $run_id )->array->[0];
    }

    sub release_driver_lock ( $class, $db, $run_id ) {
        $db->query( sprintf( $DRIVER_LOCK, 'pg_advisory_unlock' ), $run_id );
    }

    # Gives $code this run, as it is now, while no other call of alone has it, and returns what $code returns: a promise
    # is at work until it settles. When another call has the run, returns undef at once and does not run $code, so $code
    # itself answers with something defined. It never waits: this process may be the one that has to finish that call.
    #
    # The lock has a connection of its own for as long, because a connection that has it would get it again, and because
    # $code may leave a failed transaction on $db. It is not the lock of a driver, and neither keeps the other out.
    #
    # There is no limit in time. Letting go of a step that is still at work would let a second call do the work twice, so
    # what a step waits for has to have a limit itself, as a request to Stripe has. A promise that nobody holds any more
    # is freed, and the lock with it.
    #
    # Never call it in a transaction: the lock goes when $code ends and not when the caller commits, so the next call
    # would read what was there before. And when its connection is lost during the work, a second call can get in: what
    # must not happen twice needs a check of its own in $code, as the count of processed steps is.
    my $ALONE_LOCK = q{SELECT %s(hashtextextended('workflow_run_alone:' || ?, 0))};

    method alone ( $db, $code ) {
        $db = $db->db if $db isa Registry::DAO;
        my $own = $db->pg->db;
        return undef unless $own->query( sprintf( $ALONE_LOCK, 'pg_try_advisory_lock' ), $id )->array->[0];

        my $pid  = $$;
        my $lock = scope_guard sub {
            # A process that $code started has a copy of this, and shares the connection. One that ends closes it anyway.
            return if $$ != $pid || ${^GLOBAL_PHASE} eq 'DESTRUCT';
            try { $own->query( sprintf( $ALONE_LOCK, 'pg_advisory_unlock' ), $id ) }
            # Never back to the pool with the lock. What $code did stands, so this is no error of the call.
            catch ($e) { $own->disconnect }
        };

        my $now    = Registry::DAO::WorkflowRun->find( $db, { id => $id } ) // croak "WorkflowRun id=$id is no longer there";
        my $result = $code->($now);
        return $result isa Mojo::Promise ? $result->finally( sub { undef $lock } ) : $result;
    }

    method has_continuation { defined $continuation_id }

    method continuation ($db) {
        return unless $continuation_id;
        Registry::DAO::WorkflowRun->find( $db, { id => $continuation_id } );
    }

    method save($db) {
        return $self->update($db, {
            data => { -json => $data },
            latest_step_id => $latest_step_id
        });
    }
}

# A start refused because the runner holds no live right to the workflow (or has spent it): the gate renders it as a page.
package Registry::DAO::WorkflowRun::NotIncluded { use Mojo::Base 'Registry::DAO::Entitlement::Refused' }
