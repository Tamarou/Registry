# ABOUTME: The record of processed steps: one row each time a step of a run is processed, with who did it and how it ended.
# ABOUTME: It holds no answers, which are in the run. Rows are only added, and go when their run is deleted.
use 5.42.0;
use Object::Pad;

class Registry::DAO::WorkflowRunStep :isa(Registry::DAO::Object) {
    use Carp qw(croak);

    field $id           :param :reader;
    field $run_id       :param :reader;
    field $step         :param :reader;    # the slug, which outlives the row in workflow_steps
    field $processed_at :param :reader;
    field $person_id    :param :reader;    # undef for a visitor who is not signed in, and for a job
    field $client_id    :param :reader;    # the OAuth client, when it came through the connector
    field $job          :param :reader;    # the task's name, when a job ran it
    field $outcome      :param :reader;    # moved, stayed, refused or failed

    sub table { 'workflow_run_steps' }

    # A slip of the caller dies here: $given of $what must have each of @$needed, and no key but those and @$allowed. One
    # of @$allowed may be undef, but not empty.
    my sub check ( $what, $given, $needed, $allowed = [] ) {
        my %known = map { $_ => 1 } @$needed, @$allowed;
        croak "$what has no $_" for grep { !$known{$_} } sort keys %$given;
        croak "$what has an empty $_" for grep { defined $given->{$_} && !length $given->{$_} } @$allowed;
        croak "$what needs $_" for grep { !length( $given->{$_} // '' ) } @$needed;
        return;
    }

    # Adds the row for a step that was processed: { run_id, step, outcome, by }, with "by" as { person, client, job },
    # each optional. It joins the caller's transaction.
    sub record ( $class, $db, $data ) {
        check( 'record', $data, [qw( run_id step outcome )], ['by'] );
        my $by = $data->{by} // {};
        croak 'by must be a hash' unless ref $by eq 'HASH';
        check( 'by', $by, [], [qw( person client job )] );
        croak "record has a reference as $_" for grep { ref $data->{$_} } qw( run_id step outcome );    # SQL::Abstract would read it as SQL
        croak "by has a reference as $_" for grep { ref $by->{$_} } qw( person client job );
        return $class->create( $db, { $data->%{qw( run_id step outcome )}, person_id => $by->{person}, client_id => $by->{client}, job => $by->{job} } );
    }

    # The rows of a run, oldest first.
    sub of_run ( $class, $db, $run_id ) {
        croak 'of_run needs a run_id' unless defined $run_id;
        return [ $class->find( $db, { run_id => $run_id }, [qw( processed_at id )] ) ];
    }

    # What { client_id, person_id, limit } says this app did for this person, the newest "limit" rows, newest first, each
    # { processed_at, workflow, step, label, outcome, run_id }. "workflow" is its name. "label" falls back as the
    # progress bar's does, to the step's description and then to its slug, which is all that is left of a step that is gone.
    sub by_client ( $class, $db, $asked ) {
        check( 'by_client', $asked, [qw( client_id person_id limit )] );
        croak "limit must be a whole number above 0, not '$asked->{limit}'" unless $asked->{limit} =~ /\A[1-9][0-9]*\z/;
        $db = $db->db if $db isa Registry::DAO;
        return $db->query( <<~'SQL', $asked->@{qw( client_id person_id limit )} )->hashes->to_array;
            SELECT d.processed_at, w.name AS workflow, d.step, d.outcome, d.run_id,
                   COALESCE( NULLIF( btrim(s.label), '' ), NULLIF( btrim(s.description), '' ), d.step ) AS label
              FROM workflow_run_steps d
              JOIN workflow_runs r ON r.id = d.run_id
              JOIN workflows w ON w.id = r.workflow_id
              LEFT JOIN workflow_steps s ON s.workflow_id = w.id AND s.slug = d.step
             WHERE d.client_id = ? AND d.person_id = ?
             ORDER BY d.processed_at DESC, d.id DESC
             LIMIT ?
            SQL
    }

    # The apps that did something for the person $person_id, { client_id, client_name } each, the last to do so first,
    # whether they are still connected or not.
    sub clients_of ( $class, $db, $person_id ) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->query( <<~'SQL', $person_id )->hashes->to_array;
            SELECT c.id AS client_id, c.client_name
              FROM workflow_run_steps d JOIN oauth_clients c ON c.id = d.client_id
             WHERE d.person_id = ?
             GROUP BY c.id
             ORDER BY max(d.processed_at) DESC, c.id
            SQL
    }

    # What was recorded stays as it is.
    method update (@) { croak 'a processed step is never changed' }
}

1;
