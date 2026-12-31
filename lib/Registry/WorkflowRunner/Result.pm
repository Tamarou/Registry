# ABOUTME: What came of a step that Registry::WorkflowRunner was asked to run, for any caller: the web makes a page of it.
# ABOUTME: It says how the step ended and where the run now waits. Parts of it lead to what people typed, so not all of it may be passed on.
use 5.42.0;
use Object::Pad;

# These can carry the run's data, and so the details of a family: "run" and "parent", which are runs and have it whole,
# and in "given", "typed", which is what was typed, and "template_data", which is what the step's page shows. A caller
# that answers for the connector must not pass them on.
class Registry::WorkflowRunner::Result :strict(params) {
    # How it ended, by the rule of the record of processed steps (docs/architecture/workflows.md):
    #   moved       the answers are taken, and the run waits at "step"
    #   stayed      nothing was wrong, and the run stands where it stood
    #   refused     the step says that something is wrong: "errors", or its page, says what
    #   redirected  the person has to go to $given->{redirect} first, and the run waits
    #   finished    the run is over; "parent" is where to go on, if another run waited for it
    #   stopped     "step" is closed to the app that asked and was not processed, and "stop" says why. The answers to an open
    #               step before it are taken
    field $kind :param :reader;
    field $run  :param :reader;

    # The step at which the run now waits, or undef when it is over. After "stopped" the closed step.
    field $step :param :reader = undef;

    # What the step returned for its caller, such as redirect and template_data.
    field $given :param :reader = {};

    # { workflow, run, step } of the run that waited for this one, once this one is over.
    field $parent :param :reader = undef;
    field $stop   :param :reader = undef;

    # { step => its slug, errors => [texts] } when the answers were saved and a step after them, which had nothing to ask,
    # refused or died. Only an app is told; "kind" is then what came of the answers.
    field $not_passed :param :reader = undef;

    # Why no step was given the answers, or undef when one was. Nothing has changed then.
    #   over            the run is over
    #   another_choice  they choose from the list that the run began with, and each choice begins a run of its own
    #   saved_before    they are of a record from a list, and that is saved
    #   elsewhere       the run waits at another step
    field $not_taken :param :reader = undef;

    # What is wrong, each a text, or a hash with "field" and "message".
    my sub refusals ($given) {
        my $shown = ref $given->{template_data} eq 'HASH' ? $given->{template_data}{errors} : undef;
        my $wrong = $given->{_validation_errors} || $given->{errors} || $shown || [];
        return ref $wrong eq 'ARRAY' ? @$wrong : $wrong;
    }

    # What is wrong, in words.
    method errors () { return map { ref $_ eq 'HASH' ? $_->{message} : $_ } refusals($given) }

    # What the step says about answers that it took, in sentences of Registry's own, such as a time that the clocks skip. They
    # hold nothing that was typed but dates and times, so they may be passed on.
    method says () { return ( $given->{registry_says} // [] )->@* }

    # The same as errors, for the fields that it is known of: { field => text }, the first text of each.
    method field_errors () {
        my %of = ( $given->{field_errors} // {} )->%*;
        $of{ $_->{field} } //= $_->{message} for grep { ref $_ eq 'HASH' && defined $_->{field} } refusals($given);
        return \%of;
    }
}

1;
