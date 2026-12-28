# ABOUTME: platform-revenue's step: the revenue share each tenant's charges recorded, for admins of the operator right's holder.
# ABOUTME: Read through Tenant->platform_revenue; unreadable terms are logged.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::PlatformRevenue :isa(Registry::DAO::WorkflowSteps::PlatformPage) {
    use constant CONNECTOR => 'open';
    use Registry::DAO::Tenant;

    use constant AUTHORITY => 'operator';

    sub page_data ( $class, $db, %opt ) {
        my $revenue = Registry::DAO::Tenant->platform_revenue($db);
        $opt{log}->warn("Platform terms unreadable for tenant $_->{slug}: $_->{terms_failure}")
          for grep { $_->{terms_failure} && $opt{log} } @{ $revenue->{tenants} };
        return { revenue => $revenue };
    }
}

1;
