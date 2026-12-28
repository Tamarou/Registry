# ABOUTME: platform-runbook's step: payments with money still owed back and shares nobody has decided, for the platform's admins.
# ABOUTME: Read through Tenant->unpaid_obligations.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::PlatformRunbook :isa(Registry::DAO::WorkflowSteps::PlatformPage) {
    use constant CONNECTOR => 'open';    # its template holds the people on it in private_details
    use Registry::DAO::Tenant;

    use constant AUTHORITY => 'platform_admin';

    sub page_data ( $class, $db, %opt ) {
        my $queue = Registry::DAO::Tenant->unpaid_obligations($db);
        $opt{log}->warn("Runbook cannot read the payments of tenant $_->{slug}: $_->{error}") for grep { $opt{log} } $queue->{unreadable}->@*;
        return { queue => $queue };
    }
}

1;
