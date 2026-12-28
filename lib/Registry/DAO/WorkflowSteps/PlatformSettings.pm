# ABOUTME: platform-settings' step: every platform setting with its value and default, for the platform's admins.
# ABOUTME: Read through PlatformSetting->all; a change posts to its own route.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::PlatformSettings :isa(Registry::DAO::WorkflowSteps::PlatformPage) {
    use constant CONNECTOR => 'open';
    use Registry::DAO::PlatformSetting;

    use constant AUTHORITY => 'platform_admin';

    sub page_data ( $class, $db, %opt ) {
        return { settings => Registry::DAO::PlatformSetting->all($db) };
    }
}

1;
