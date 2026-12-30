# ABOUTME: The platform web component offer-choice: the tenant's offers, one of which an admin chooses to take back.
# ABOUTME: Its HTML is in themes/1/components/offer-choice.html.ep. The step ChooseOfferToTakeBack gives it the offers.
use 5.42.0;
use utf8;
use Object::Pad;

use Registry::Theme::Component;

class Registry::Theme::V1::OfferChoice :isa(Registry::Theme::Component) {
    method name     { return 'offer-choice' }
    method describe { return 'Your offers with their prices, to choose the one to take back. It says so when you have none.' }
    method roles    { return ['admin'] }

    method data ( $db, $options, $request ) {
        my $typed = ( $request->{typed} // {} )->{offer};
        return {
            offers => $request->{step_data}{offers} // [],
            why    => $request->{step_data}{why},
            stays  => $request->{step_data}{stays} // [],
            action => $request->{action},
            chosen => defined $typed && !ref $typed ? $typed : '',
            error  => $request->{errors}{offer},
        };
    }

    method example ( $db, $options, $request ) {
        return { $self->data( $db, $options, { step_data => {}, errors => {}, action => $request->{action} } )->%*, offers => [
            { id => 'sample-1', name => 'Sample offer',         price => '$120', state => 'on sale' },
            { id => 'sample-2', name => 'Another sample offer', price => '$90',  state => 'off sale' },
        ] };
    }
}

1;
