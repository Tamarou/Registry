# ABOUTME: A platform screen's one step: its landing_data is the page, served only to a requester its AUTHORITY admits.
# ABOUTME: A page only: nothing posted to it is kept and no run of it starts. Each screen names its guard and its page_data.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::PlatformPage :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'not yet';
    use Registry::Guard;

    # The guard the screen's route held; each screen names its own.
    use constant AUTHORITY => 'platform_admin';

    # The page is its GET: the workflow controller starts no run of a
    # workflow whose first step says this.
    sub page_only ($class) { 1 }

    # What the screen shows, read through its DAO. Asked only once the
    # requester is admitted, with landing_data's named options (log).
    sub page_data ( $class, $db, %opt ) { return {} }

    # The screen's data for a requester AUTHORITY admits on the platform. Named:
    # requester (see Registry::Guard), and log, where a screen reports what it
    # could not read. Anyone else, or no requester, gets a Registry::Refusal
    # and nothing read.
    sub landing_data ( $class, $db, $params = {}, %opt ) {
        if ( my $refusal = Registry::Guard::step_refusal( $db, $opt{requester}, $class->AUTHORITY ) ) { return $refusal }
        return $class->page_data( $db, %opt );
    }

    method process ( $db, $form_data, $run = undef ) { return {} }
}

1;
