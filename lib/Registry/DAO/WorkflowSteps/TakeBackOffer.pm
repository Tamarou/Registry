# ABOUTME: offer-withdrawal step: shows what taking the chosen offer back means, and does it when the button is pressed.
# ABOUTME: The offer is read again each time, so what is shown and what is done are of the offer as it is then.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::TakeBackOffer :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'open';
    use Registry::DAO::Offer;
    use Registry::DAO::WorkflowSteps::ChooseOfferToTakeBack;

    my $CHOOSE = 'Registry::DAO::WorkflowSteps::ChooseOfferToTakeBack';
    my %DO     = ( off_sale => 'take_off_sale', remove => 'remove' );

    # The offer that $run chose, also once it was removed, or undef. The choosing step wrote its id.
    my sub chosen ( $db, $run ) {
        my $id = $run->data->{offer_to_take_back};
        return defined $id && !ref $id ? scalar Registry::DAO::Offer->find( $db, { id => $id } ) : undef;
    }

    method process ( $db, $form_data, $run = undef ) {
        my sub refused ($why) { return { stay => true, errors => [$why] } }
        if ( my $why = $CHOOSE->refusal( $db, $run ) ) { return refused($why) }
        my $offer  = chosen( $db, $run ) or return refused('Choose one of your offers');
        my $action = $form_data->{action} // '';
        my $method = !ref $action && $DO{$action} or return refused('Press the button to take the offer back');

        try { $offer->$method($db) }
        catch ($e) {
            die $e unless ref $e && $e isa Registry::DAO::Offer::Refused;
            return refused( $e->message );
        }
        return { taken_back => { name => $offer->name, action => $action, can_be_version => $offer->can_have_new_version($db) } };
    }

    # What the page shows of the offer: { id, name, price, sells, refund, holders }, who is buying it now, what promises it as
    # a make-up class, the one action that is possible now, or why there is none, and whether a new version can be
    # published to sell it again.
    method prepare_template_data ( $db, $run, $params = {} ) {
        if ( my $why = $CHOOSE->refusal( $db, $run ) ) { return { why => $why } }
        my $offer = chosen( $db, $run ) or return { why => 'Choose one of your offers first.' };

        # The page after the button, which the Back button shows again.
        return { name => $offer->name, why => 'You have done this. To take back more, choose from the list again.' }
            if $run->data->{taken_back};
        return { name => $offer->name, why => 'This offer was removed.' } if defined $offer->removed_at;

        my $state  = $offer->state($db);
        my $newest = $offer->newest_published($db);
        my $why    = $offer->why_not_taken_back($db) // ( $state eq 'on_sale' ? undef : $offer->why_not_removed($db) );
        return {
            id      => $offer->id,
            name    => $offer->name,
            state   => $state,
            holders => $offer->holders($db),
            $newest ? ( price => $newest->price_words($db), sells => $newest->sells_words($db), refund => join( ' ', $newest->refund_words ) ) : (),
            defined $why ? ( why => $why ) : ( action => $state eq 'on_sale' ? 'off_sale' : 'remove' ),
            buying         => $offer->being_bought($db),
            promised_by    => $offer->promised_by($db),
            can_be_version => $offer->can_have_new_version($db),
        };
    }
}

1;
