# ABOUTME: Where the Claude connector may go in a workflow, and the reason where it may not.
# ABOUTME: Everything is closed until code opens it: a step class with CONNECTOR, or a step of the plain base class here.
use 5.42.0;
use warnings;

package Registry::MCP::Stops;

use Mojo::File ();
use YAML::XS   ();
use Registry::DAO::WorkflowStep;

my $BASE = 'Registry::DAO::WorkflowStep';

# The shipped steps of the plain base class, which cannot speak for itself: it
# keeps whatever is posted to it, for a step that only collects or a last page.
our %BASE_STEP = (
    'entitlement-change/done'                => 'people',
    'entitlement-decision/done'              => 'people',
    'entitlement-refund/done'                => 'people',
    'in-studio-class-setup/complete'         => 'open',
    'in-studio-schedule/complete'            => 'open',
    'location-management/complete'           => 'open',
    'makeup-booking/done'                    => 'people',
    'offer-publishing/complete'              => 'open',
    'offer-withdrawal/complete'              => 'open',
    'platform-fee-refund-exception/complete' => 'money',
    'program-creation/complete'              => 'open',
    'program-location-assignment/complete'   => 'open',
    'program-type-management/complete'       => 'open',
    'session-setup/complete'                 => 'open',
    'tenant-signup/profile'                  => 'not yet',
    'tenant-signup/users'                    => 'not yet',
    'user-creation/info'                     => 'open',         # see below
    'workflow-creation/info'                 => 'not yet',
    'workflow-creation/landing'              => 'not yet',
);

# user-creation/info is open though the person it asks for may be a parent: whoever
# asks gives the name and address themselves, the page shows only what this run was given,
# and the step that makes the account is closed.

# The workflows whose first page can be read without starting a run. What they show
# of children, families and payers stands in private_details in their templates.
our %PAGE = map { $_ => 1 } qw(
    admin-dashboard program-setup offer-publishing user-creation tenant-storefront registry-storefront
    platform-dashboard platform-tenants platform-revenue platform-usage
    platform-runbook platform-settings
);

# The reasons at which a run may stand, for the person to go on in the browser.
my %MAY_ENTER = map { $_ => 1 } qw( money access agreement );

# The slugs of the workflows Registry ships, read once at load from the
# application's own folder, which is found from this file and not from the
# working directory. A folder without any would close everything without a word.
my %SHIPPED = map { $_->{slug} => 1 } map { YAML::XS::Load( $_->slurp ) }
    Mojo::File::curfile->to_abs->dirname->dirname->dirname->dirname->child('workflows')
    ->list_tree->grep(qr/\.ya?ml\z/)->each;
die "Registry::MCP::Stops found no shipped workflows\n" unless %SHIPPED;

# Why the connector may not take $step of $workflow, or undef when it may.
# authored_by alone does not say that a workflow is shipped: what the platform's
# admin builds is authored by registry too.
sub reason ( $class, $db, $workflow, $step, $run = undef ) {
    return 'not yet'
        unless $SHIPPED{ $workflow->slug }
        && ( $workflow->authored_by // '' ) eq 'registry'
        && $step->workflow_id eq $workflow->id
        && ref $step eq $step->class;    # add_step returns an object of the base class, whatever its row's class
    return $step->connector_stop( $db, $run ) unless ref $step eq $BASE;

    my $says = $BASE_STEP{ $workflow->slug . '/' . $step->slug } // 'not yet';
    return $says eq 'open' ? undef : $says;
}

# Whether $slug is a page to read. It says nothing of who wrote the workflow: reason does.
sub is_page ( $class, $slug ) { return exists $PAGE{ $slug // '' } }

# Whether a run may be brought to a step that is closed for $reason, though not through it.
sub may_enter ( $class, $reason ) { return exists $MAY_ENTER{ $reason // '' } }

# The first step of $workflow that is closed, as { step => its slug, reason },
# or undef when the connector can take it to its end. $walk, a Registry::DAO::WorkflowWalk, has the
# steps of all workflows of $db, for a caller that asks about many.
sub first_stop ( $class, $db, $workflow, $walk = undef ) {
    my $step = ( $walk ? $walk->first($workflow) : $workflow->first_step($db) ) or return { step => undef, reason => 'not yet' };
    my %seen;
    while ( $step && !$seen{ $step->id }++ ) {
        my $reason = $class->reason( $db, $workflow, $step );
        return { step => $step->slug, reason => $reason } if $reason;
        $step = $walk ? $walk->next($step) : $step->next_step($db);
    }
    return undef;
}

1;
