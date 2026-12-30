# ABOUTME: The platform web component offer-take-back: one offer, what taking it back means, and the button that does it.
# ABOUTME: Its HTML is in themes/1/components/offer-take-back.html.ep. The step TakeBackOffer gives it the offer.
use 5.42.0;
use utf8;
use Object::Pad;

use Registry::Theme::Component;

class Registry::Theme::V1::OfferTakeBack :isa(Registry::Theme::Component) {
    method name     { return 'offer-take-back' }
    method describe { return 'The chosen offer: its price, what it sells, who holds it, and what it means to take it back. It has the button, or says why there is none.' }
    method roles    { return ['admin'] }

    # What a page shows of $offer, as TakeBackOffer prepares it. A page without the step's data has a sentence.
    my sub shown ( $offer, $action ) {
        my $held  = $offer->{holders} // { now => 0, ever => 0 };
        my $does  = $offer->{action} // '';
        my $state = $offer->{state}  // '';
        my $again = $offer->{can_be_version} ? 'You can put it back on sale from Payments.' : 'To sell it again, publish it as a new offer.';
        my %means = (
            off_sale => join( ' ', 'Nobody new can get it. Whoever has it keeps what they have.',
                $offer->{buying} && $offer->{buying}{now} ? 'Somebody who is buying it now can still finish.' : (),
                $offer->{promised_by} ? "It is promised as a make-up class by $offer->{promised_by}, and a missed class there still earns one." : (), $again ),
            remove => 'It goes out of your lists for good.' . ( $state eq 'draft' ? ' It was never on sale.' : ' To sell it after that, publish it as a new offer.' ),
        );
        return {
            name      => $offer->{name},
            action    => $action,
            does      => $offer->{action},
            why       => $offer->{action} ? undef : $offer->{why} // 'There is nothing to show here.',
            means     => $does ? $means{$does} : $state eq 'off_sale' && !$offer->{can_be_version} ? $again : undef,
            puts_back => $state eq 'off_sale' && $offer->{can_be_version} ? $offer->{id} : undef,
            details   => [ map { { term => $_->[0], text => $_->[1] } } grep { length $_->[1] }
                [ Price          => $offer->{price} ],
                [ 'What is sold' => $offer->{sells} ],
                [ Refunds        => $offer->{refund} ],
                [ 'Who holds it' => !$offer->{holders} ? '' : !$held->{ever} ? 'Nobody, now or before'
                    : $held->{now} == $held->{ever} ? "$held->{now} now" : "$held->{now} now, and $held->{ever} in all" ],
                [ $offer->{buying} && !$offer->{buying}{now} ? 'Not finished' : 'Being bought' => ( $offer->{buying} // {} )->{says} ] ],
        };
    }

    method data ( $db, $options, $request ) { return shown( $request->{step_data}, $request->{action} ) }

    method example ( $db, $options, $request ) {
        return shown( {
            name => 'Sample offer', state => 'on_sale', price => '$120', sells => 'Sample class', refund => 'Full refund up to 48 hours before.',
            holders => { now => 8, ever => 11 }, action => 'off_sale', can_be_version => true,
        }, $request->{action} );
    }
}

1;
