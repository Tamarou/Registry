# ABOUTME: Test helper: the phases Stripe returns for a subscription schedule made from instalment_schedule_params.
# ABOUTME: Shaped as Stripe's object is (start_date, end_date, items with their price expanded; no iterations), counted independently of lib/.
use 5.42.0;
use warnings;

package Test::Registry::StripeSchedule;

use Exporter 'import';
our @EXPORT_OK = qw( phases_of );

use DateTime;

# phases_of($params): one phase per phases[i] in the request. The first starts
# at start_date and each later one where the last ended; a phase ends after its
# iterations whole intervals of the schedule's billing anchor, which is its
# start, clamped to a shorter month as Stripe bills ("January 31 ... February
# 28, then March 31").
sub phases_of ($p) {
    my $anchor = DateTime->from_epoch( epoch => $p->{start_date}, time_zone => 'UTC' );
    my ( $steps, @phases ) = (0);
    for my $i ( 0 .. 99 ) {
        last unless exists $p->{"phases[$i][iterations]"};
        my $by = "phases[$i][items][0][price_data][recurring]";
        my ( $unit, $count ) = ( $p->{"$by\[interval]"}, $p->{"$by\[interval_count]"} );
        my $at = sub ($n) {
            $unit eq 'week'
                ? $anchor->clone->add( weeks => $n * $count )
                : $anchor->clone->add( months => $n * $count, end_of_month => 'limit' );
        };
        my $start = $at->($steps);
        $steps += $p->{"phases[$i][iterations]"};
        push @phases, {
            start_date => $start->epoch,
            end_date   => $at->($steps)->epoch,
            # Expanded, as asked for with expand[]=data.phases.items.price: the price object with its amount.
            items      => [ { price => { id => 'price_x', unit_amount => $p->{"phases[$i][items][0][price_data][unit_amount]"} }, quantity => 1 } ],
        };
    }
    return \@phases;
}

1;
