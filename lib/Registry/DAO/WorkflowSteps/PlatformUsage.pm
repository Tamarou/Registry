# ABOUTME: platform-usage's step: metered uses per tenant and meter, and the resource limits, for admins of the operator right's holder.
# ABOUTME: Read through MeteringEvent; a limit is changed by its own POST route.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::PlatformUsage :isa(Registry::DAO::WorkflowSteps::PlatformPage) {
    use constant CONNECTOR => 'open';
    use Registry::DAO::MeteringEvent;

    use constant AUTHORITY => 'operator';

    sub page_data ( $class, $db, %opt ) {
        return {
            usage  => Registry::DAO::MeteringEvent->usage_by_tenant($db),
            limits => Registry::DAO::MeteringEvent->resource_limits($db),
        };
    }
}

1;
