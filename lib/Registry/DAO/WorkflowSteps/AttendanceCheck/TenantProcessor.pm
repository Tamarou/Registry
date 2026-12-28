use 5.42.0;

use Object::Pad;

class Registry::DAO::WorkflowSteps::AttendanceCheck::TenantProcessor :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'people';
    use Registry::Guard;
    use Registry::DAO::Tenant;

    method process($db, $continuation, $run = undef) {
        # Every tenant's schema is the platform's to sweep: a tenant's own row
        # composing this step sweeps nothing.
        Registry::Guard::refuse_in_schema( $db, 'request_on_platform' );
        $run //= do { my ($w) = $self->workflow($db); $w->latest_run($db) };
        my $tenants = Registry::DAO::Tenant->get_all_tenant_schemas($db);
        
        # Store tenant list in run data for other steps to process
        my $tenant_slugs = [ map { $_->{slug} } @$tenants ];
        
        $run->update_data($db, {
            tenant_schemas => $tenant_slugs,
            current_tenant_index => 0
        });
        
        return;
    }
}