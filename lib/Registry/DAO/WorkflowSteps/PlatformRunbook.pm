# ABOUTME: platform-runbook's step: payments with money still owed back and shares nobody has decided, for the platform's admins.
# ABOUTME: Read through Tenant->unpaid_obligations.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::PlatformRunbook :isa(Registry::DAO::WorkflowSteps::PlatformPage) {
    use constant CONNECTOR => 'people';    # until its page marks who must not be read
    use Registry::DAO::Tenant;

    use constant AUTHORITY => 'platform_admin';

    sub page_data ( $class, $db, %opt ) {
        return { queue => Registry::DAO::Tenant->unpaid_obligations($db) };
    }
}

1;
