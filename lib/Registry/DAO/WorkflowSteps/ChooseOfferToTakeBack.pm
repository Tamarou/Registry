# ABOUTME: offer-withdrawal step: the admin chooses which of the tenant's offers to take off sale or remove.
# ABOUTME: Offers are read from the run's own schema, so another tenant's are never listed or accepted.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::ChooseOfferToTakeBack :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'open';
    use Registry::DAO::Offer;
    use Registry::DAO::Tenant;

    my $NOT_YOURS = 'Choose one of your offers';
    my %STATE     = ( on_sale => 'on sale', off_sale => 'off sale', draft => 'not published yet' );

    # Each choice begins a run of its own, so that two pages that are open keep the offer each was opened for.
    method is_list () { true }

    # Why the person of $run may take back no offer, or undef for an admin of the tenant whose schema this is. The
    # per-slug role gate does not cover a workflow that staff composed around these steps, so they ask for themselves.
    sub refusal ( $class, $db, $run ) {
        my $user   = ref $run->data->{user} eq 'HASH' ? $run->data->{user} : {};
        my $tenant = $db->query('SELECT current_schema()')->array->[0];
        return undef if ( Registry::DAO::Tenant->role_in( $db, $tenant, $user->{id} ) // '' ) eq 'admin';
        return 'Only an administrator of this tenant can take back an offer';
    }

    method process ( $db, $form_data, $run = undef ) {
        if ( my $why = __PACKAGE__->refusal( $db, $run ) ) { return { stay => true, errors => [$why] } }

        # A run begins with nothing chosen, and then the page only shows the list.
        my ( $action, $id ) = map { ref $_ ? '' : $_ // '' } $form_data->@{qw( action offer )};
        return { stay => true } unless $action eq 'choose';
        return { stay => true, errors => [$NOT_YOURS], field_errors => { offer => $NOT_YOURS } }
            unless grep { $_->id eq $id } Registry::DAO::Offer->to_take_back($db)->@*;
        return { offer_to_take_back => $id };
    }

    method prepare_template_data ( $db, $run, $params = {} ) {
        if ( my $why = __PACKAGE__->refusal( $db, $run ) ) { return { offers => [], why => $why } }
        return { offers => [ map {
            my $newest = $_->newest_published($db);
            +{ id => $_->id, name => $_->name, price => $newest && $newest->price_words($db), state => $STATE{ $_->state($db) } };
        } Registry::DAO::Offer->to_take_back($db)->@* ], stays => [ map { $_->name } grep { $_->why_not_taken_back($db) } Registry::DAO::Offer->for_admin($db)->@* ] };
    }
}

1;
