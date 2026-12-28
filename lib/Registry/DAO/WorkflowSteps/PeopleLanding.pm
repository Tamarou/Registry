# ABOUTME: user-creation's landing step: the request tenant's people, for a requester the workflow serves.
# ABOUTME: Lists through the people page's DAO, refuses anyone else before it reads, and processes no input.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::PeopleLanding :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'open';
    use Registry::DAO::Tenant;
    use Registry::DAO::User;
    use Registry::Guard;

    # user-creation's roles: the tenant's admins and staff.
    use constant AUTHORITY => 'admin_or_staff';

    # What a person's row shows. Named, so a field added to the user object
    # (a hash, a token) reaches the page only by being listed here.
    use constant FIELDS => qw( id username name email user_type invite_pending email_verified_at deactivated_at finances );

    # The people page's list, as plain hashes with each person's role in the
    # request's tenant. Named: requester (see Registry::Guard). A requester
    # who is not this tenant's admin or staff, or none, gets a
    # Registry::Refusal and nothing read.
    sub landing_data ( $class, $db, $params = {}, %opt ) {
        if ( my $refusal = Registry::Guard::step_refusal( $db, $opt{requester}, AUTHORITY ) ) { return $refusal }
        my $tenant = $opt{requester}{tenant};
        my @people = map {
            my $user = $_;
            +{ ( map { $_ => $user->$_ } FIELDS ), role => Registry::DAO::Tenant->role_in( $db, $tenant, $user->id ) }
        } Registry::DAO::User->people($db);
        return { people => \@people };
    }

    # The landing page only links onward; nothing posted to it is kept.
    method process ( $db, $form_data, $run = undef ) { return {} }
}

1;
