# ABOUTME: Says what the page of a workflow's step, or its landing page, is given, for every caller that renders one.
# ABOUTME: The functions take the controller and give arguments for its render, which chooses between a page of the theme and an .ep file.
package Registry::WorkflowScreen;
use 5.42.0;
use utf8;

use Carp       qw(croak);
use Mojo::JSON qw(encode_json);
use Registry::Refusal;

# Names that say what is rendered and how, or that a page is given here. Mojolicious runs
# an argument named inline as Perl, and self and c are the controller in every template. The last line is
# what the application keeps in the stash about the request and the page: current_user says who is asking.
my %IS_NO_DATA = map { $_ => 1 } qw(
    action app cb controller data extends format handler inline json layout namespace path template text variant
    run step workflow errors_json data_json workflow_progress outcome_definition_id self c
    current_user tenant request_started title_html refused
);

# The entries of $data that may be arguments of render: those that a template can have as variables, and
# that take the place of nothing. An answer posted under another name is still in data_json.
my sub as_variables ( $c, $data ) {
    my $stash = $c->stash;
    return map { $_ => $data->{$_} } grep { /\A[a-zA-Z]\w*\z/a && !$IS_NO_DATA{$_} && !exists $stash->{$_} } keys %$data;
}

# How the template $name is given what its step prepared. A page of the theme gets it whole, under one
# key, so that no field called status, title or action takes the place of the page's own. An .ep file
# reads each field from the stash, so it gets those that may be there.
my sub given_step_data ( $c, $name, $data ) {
    return $c->page_for($name) ? ( step_data => $data ) : as_variables( $c, $data );
}

my %IS_OPTION = map { $_ => 1 } qw( errors params template_data also );

# The arguments of render, in a hash, for the page of $step in $run, or undef when the step has nothing for what was
# asked, such as an unknown section. $runner is the Registry::WorkflowRunner of who asks. %opt may have:
#   errors         what was wrong with the answers, a list of texts that the page shows
#   params         what the address asks for besides, such as a filter: the step's prepare_template_data gets it
#   template_data  what the step prepared, from a caller that has it already. Then params are not looked at
#   also           a hash of more arguments
# This writes nothing itself, but a step may while it prepares its page: that of entitlement-decision marks requests
# moot whose booking has ended, and names their runs once. So a caller asks the runner for page_data itself, gives it
# here as template_data, and calls the runner's drive_waiting with it, or those runs wait for ever.
sub of_step ( $c, $runner, $run, $step, %opt ) {
    croak "of_step has no option $_" for grep { !$IS_OPTION{$_} } sort keys %opt;

    # A step may give the name of one part of its page, to be shown alone.
    my %data = ( $opt{template_data} // $runner->page_data( $step, $run, $opt{params} // {} ) )->%*;
    return undef if delete $data{_not_found};
    my $part = delete $data{_section};

    my $slug     = $run->workflow( $c->dao->db )->slug;
    my $template = join '/', $slug, $part || $step->slug;
    my $errors   = $opt{errors} // [];
    return {
        template              => $template,
        workflow              => $slug,
        step                  => $step->slug,
        errors                => $errors,
        status                => 200,
        action                => $c->url_for( 'workflow_process_step', workflow => $slug, run => $run->id, step => $step->slug ),
        outcome_definition_id => $step->outcome_definition_id,
        run                   => $run,
        data_json             => encode_json( $run->data || {} ),
        errors_json           => encode_json($errors),
        workflow_progress     => progress( $c, $run, $step ),
        ( $opt{also} // {} )->%*,
        given_step_data( $c, $template, \%data ),
    };
}

# The same for the page "<slug>/index" of $workflow, which is shown before there is a run, or a Registry::Refusal. A
# first step that knows what the page says before any run exists (signup's waitlist and held place) says it, to the
# requester it is told of; it answers a requester it refuses with a refusal alone. %opt may have params, what the
# address asks for besides, as of_step has it; without it that is what the request has.
sub of_landing ( $c, $workflow, $first_step, %opt ) {
    croak "of_landing has no option $_" for grep { $_ ne 'params' } sort keys %opt;
    my $slug    = $workflow->slug;
    my $landing = $first_step && $first_step->can('landing_data')
        ? $first_step->landing_data( $c->dao->db, $opt{params} // $c->req->params->to_hash, requester => $c->requester, log => $c->app->log ) : {};
    return $landing if $landing isa Registry::Refusal;
    return {
        template => "$slug/index",
        action   => $c->url_for( 'workflow_start', workflow => $slug ),
        %$landing,
    };
}

# Whether the workflow $slug has a page "<slug>/index". Without one, its first page is that of its first step.
sub has_landing ( $c, $slug ) {
    return !!$c->app->renderer->template_path( { template => "$slug/index", format => 'html', handler => 'ep' } );
}

# Where $step stands in the workflow of $run, as the layout shows it: the names, and the addresses of the steps before it.
sub progress ( $c, $run, $step ) {
    my $db       = $c->dao->db;
    my $workflow = $run->workflow($db);
    my $steps    = $workflow->get_ordered_steps($db);
    return {} unless @$steps;

    # The first step, for one that is not among them.
    my ($at) = grep { $step && $steps->[$_]{id} eq $step->id } keys @$steps;
    $at //= 0;

    # `label` is written for the person being walked through the workflow. `description` is the note for whoever
    # maintains it -- "Tenant users page" -- so it is only the fallback, ahead of a title-cased slug.
    my @names = map { ( ( $_->{label} // '' ) =~ /\S/ ? $_->{label} : $_->{description} ) || step_name( $_->{slug} ) } @$steps;

    # ponytail: the component splits these on ',' (workflow-progress.js),
    # so one name carrying a comma would render as two steps and every
    # label after it would belong to the wrong one. Replacing it keeps
    # name and step aligned, which is the part that matters. Upgrade path
    # is a JSON attribute, which means changing both ends.
    s/,/ /g for @names;

    # Only the steps before this one have an address.
    my @addresses = map {
        $_ < $at ? $c->url_for( 'workflow_step', workflow => $workflow->slug, run => $run->id, step => $steps->[$_]{slug} ) : ''
    } keys @$steps;

    return {
        current_step    => $at + 1,
        total_steps     => scalar @$steps,
        step_names      => join( ',', @names ),
        step_urls       => join( ',', @addresses ),
        completed_steps => join( ',', 1 .. $at ),
    };
}

# A slug as a name: "profile-setup" is "Profile Setup".
sub step_name ($slug) { return $slug =~ s/-/ /gr =~ s/\b(\w)/\u$1/gr }

1;
