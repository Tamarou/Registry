# ABOUTME: The page editor's one step, which never completes: every answer is one of its screens.
# ABOUTME: It asks again who is there before it does anything, because any workflow may name this class.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::PageEditor :isa(Registry::DAO::WorkflowStep) {
    use Registry::DAO::Tenant;
    use Registry::Guard;

    # A POST to the workflow's own address would start a run and drop the promise of a save, so it is
    # answered 405. A form posts to its run. A GET starts a run, because there is no landing page.
    sub page_only ($class) { 1 }

    # A form says in `do` what it asks for. Nothing is built yet, so the answer is always the list.
    method process ( $db, $form, $run = undef ) {
        my $user    = $form->{user} // {};    # the controller's; it drops a posted one
        my $tenant  = Registry::DAO::Tenant->schema_slug($db);
        my $role    = Registry::DAO::Tenant->role_in( $db, $tenant, $user->{id} );
        my $refusal = Registry::Guard::step_refusal( $db, { user => $user, role => $role, tenant => $tenant }, 'admin' );
        die $refusal if $refusal;

        return { stay => 1, template_data => $self->prepare_template_data( $db, $run ) };
    }

    # All under one key, because an .ep page gets each key as a variable, and some names are taken.
    method prepare_template_data ( $db, $run, $params = {} ) {
        return { screen => { name => 'list' } };
    }
}

1;
