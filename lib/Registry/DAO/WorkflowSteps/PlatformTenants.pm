# ABOUTME: platform-tenants' step: the fleet, each tenant with what is wrong with its provisioning, for the platform's admins.
# ABOUTME: Read through Tenant->fleet; a tenant whose terms cannot be read is logged.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::PlatformTenants :isa(Registry::DAO::WorkflowSteps::PlatformPage) {
    use constant CONNECTOR => 'open';
    use Registry::DAO::Tenant;

    use constant AUTHORITY => 'platform_admin';

    sub page_data ( $class, $db, %opt ) {
        my $fleet = Registry::DAO::Tenant->fleet($db);
        $opt{log}->warn("Platform terms unreadable for tenant $_->{slug}: $_->{terms_failure}")
          for grep { $_->{terms_failure} && $opt{log} } @$fleet;
        $opt{log}->warn("Schema unreadable for tenant $_->{slug}: $_->{schema_failure}")
          for grep { $_->{schema_failure} && $opt{log} } @$fleet;
        return { fleet => $fleet };
    }
}

1;
