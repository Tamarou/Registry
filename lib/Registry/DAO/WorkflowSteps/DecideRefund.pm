# ABOUTME: entitlement-refund step: works out what a refund would return, then asks an admin or, with no approval needed, approves it.
# ABOUTME: Sends and records nothing; a refusal opens no request, so a drop the policy refuses leaves its instalments billing.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::DecideRefund :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'people';
    use Registry::DAO::Entitlement;
    use Registry::DAO::EntitlementRequest;
    use Registry::DAO::OfferVersion;
    use Registry::DAO::WorkflowSteps::ApplyRefundPolicy;
    use Registry::DAO::WorkflowSteps::ChooseChangeTarget;

    # The refund terms its page shows: the offer's name and its stamped refund
    # policy, in the offer's words.
    method prepare_template_data ( $db, $run, $params = {} ) {
        $db = $db->db if $db isa Registry::DAO;
        my $id = $run->data->{refund_entitlement_id};
        my $entitlement = defined $id && !ref $id && Registry::DAO::Entitlement->find( $db, { id => $id } )
            or return {};
        my $version = $entitlement->offer_version($db);
        return {
            offer_name => $db->select( 'offers', 'name', { id => $version->offer_id } )->array->[0],
            refund     => $version->policies->{refund} // {},
        };
    }

    method process ( $db, $form_data, $run = undef ) {
        $db = $db->db if $db isa Registry::DAO;
        my $id = $run ? $run->data->{refund_entitlement_id} : undef;
        my $entitlement = defined $id && !ref $id && Registry::DAO::Entitlement->find( $db, { id => $id } );
        return { stay => 1, errors => ['Choose a booking to refund'] } unless $entitlement;
        # Asked again here: another person posting to this run's URL gets no further.
        if ( my $stranger = Registry::DAO::WorkflowSteps::ChooseChangeTarget->stranger( $entitlement,
                $run->data->{user}, 'refund' ) ) {
            return { stay => 1, errors => [$stranger] };
        }

        my $apply = 'Registry::DAO::WorkflowSteps::ApplyRefundPolicy';
        if ( my $refusal = $apply->refusal( $db, $entitlement ) ) {
            return { refund_refused => $refusal };
        }
        my $outcome = $apply->outcome( $db, $entitlement );
        my $policy  = $entitlement->offer_version($db)->policies->{refund} // {};
        return { refund_outcome => $outcome, refund_approved => 1 }
            unless Registry::DAO::OfferVersion->approval_for($policy) eq 'required';

        # Asked twice (a double submit), the run keeps the request it has.
        unless ( Registry::DAO::EntitlementRequest->for_run( $db, $run->id ) ) {
            try {
                Registry::DAO::EntitlementRequest->open( $db, {
                    entitlement_id => $entitlement->id, kind => 'refund', workflow_run_id => $run->id,
                    outcome => $outcome, requested_by => $run->data->{user}{id} } );
            }
            catch ($e) {
                die $e unless ref $e && $e isa Registry::DAO::Entitlement::Refused;
                return { stay => 1, errors => [ $e->message =~ s/\s+\z//r ] };
            }
        }
        return { refund_outcome => $outcome };
    }
}

1;
