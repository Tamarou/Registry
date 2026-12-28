# ABOUTME: Runs the steps of workflows for one person, for every caller, so that no check is in one caller and missing in another.
# ABOUTME: It knows no request, session or page address: the caller says who asks, and Registry::Controller->runner reads that off a request.
use 5.42.0;
use utf8;
use Object::Pad;

class Registry::WorkflowRunner {
    field $app            :param;                 # its log and its minion
    field $dao            :param;                 # the tenant's; held, because a handle dies with its DAO
    field $tenant         :param;                 # its slug
    field $user           :param = undef;         # { id, username, name, email, user_type, role }
    field $started_by     :param = 'anonymous';
    field $remote_address :param = undef;

    # An id that cannot be one names no run, and never reaches a query: there a hash would be an operator.
    my $RUN_ID = qr/\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i;

    # The run with this id, only if it belongs to $workflow. The
    # gate checks the slug, so a run of any other workflow -- admin-only, or one
    # with no roles -- would otherwise be reachable through a public slug.
    # undef either way, so callers answer 404 without confirming the run exists.
    method find_run ( $workflow, $id, $session_runs = [] ) {
        return undef if ref $id || ( $id // '' ) !~ $RUN_ID;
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
}
