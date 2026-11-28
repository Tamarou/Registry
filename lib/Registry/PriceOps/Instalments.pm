# ABOUTME: Instalment cadence arithmetic for an offer version's instalments plan: due dates, parts, and the fit to a last day.
# ABOUTME: Pure functions on YYYY-MM-DD strings and whole cents, shared by session-setup, checkout, holds and schedules.
package Registry::PriceOps::Instalments;
use 5.42.0;
use utf8;

use Exporter 'import';
use DateTime;

our @EXPORT_OK = qw( due_dates parts fits cadence_dates );

my %MONTHS = ( monthly => 1, quarterly => 3 );

# $plan's count due dates from $first_date, as Stripe bills them: part one
# is $first_date (taken at checkout); the schedule for the rest starts on part
# two, so weekly is every seven days, and monthly and quarterly are a whole
# number of months from part two's date, clamped to a short month but anchored
# on part two (2027-01-31, 02-28, 03-28, 04-28), not on the first.
sub due_dates ( $plan, $first_date ) {
    my ( $count, $cadence ) = $plan->@{qw( count cadence )};
    die "unknown cadence '$cadence'\n" unless $cadence eq 'weekly' || $MONTHS{$cadence};
    return [ map {
        $cadence eq 'weekly' ? _plus_days( $first_date, 7 * $_ ) : _month_part( $first_date, $MONTHS{$cadence}, $_ )
    } 0 .. $count - 1 ];
}

# The dates a Stripe schedule bills, from the start of its first phase to the
# end of its last, which Stripe reports (the end is the date after the last
# charge): every interval from $start, anchored on it, while before $end.
# Weekly is seven days; monthly and quarterly whole months, clamped to a
# short month as Stripe bills an anchor.
sub cadence_dates ( $cadence, $start, $end ) {
    die "unknown cadence '$cadence'\n" unless $cadence eq 'weekly' || $MONTHS{$cadence};
    my @dates;
    for ( my $k = 0 ; ; $k++ ) {
        my $date = $cadence eq 'weekly'
            ? _plus_days( $start, 7 * $k )
            : _date($start)->add( months => $MONTHS{$cadence} * $k, end_of_month => 'limit' )->ymd;
        return \@dates if $date ge $end;
        push @dates, $date;
    }
}

# $total_cents as [ { amount_cents, due_date } ]: the surcharge first, then an
# even split with the remainder on the last part, as
# PricingPlan::instalment_schedule. The surcharge, a percent with at most two
# places, is applied in whole basis points and rounded half up: no float.
sub parts ( $total_cents, $plan, $first_date ) {
    my ( $whole, $places ) = ( $plan->{surcharge_pct} // 0 ) =~ /\A([0-9]+)(?:\.([0-9]{1,2}))?\z/a
        or die "not a surcharge percent: $plan->{surcharge_pct}\n";
    my $bp    = $whole * 100 + substr( ( $places // '' ) . '00', 0, 2 );
    my $total = int( ( $total_cents * ( 10_000 + $bp ) + 5_000 ) / 10_000 );

    my $dates = due_dates( $plan, $first_date );
    my $each  = int( $total / @$dates );
    my $last  = $total - $each * ( @$dates - 1 );
    return [ map { { amount_cents => $_ == $#$dates ? $last : $each, due_date => $dates->[$_] } } 0 .. $#$dates ];
}

# Whether $plan's last payment, the first due on $first_date, falls on or
# before $last_day. ISO dates compare as strings.
sub fits ( $plan, $first_date, $last_day ) {
    return due_dates( $plan, $first_date )->[-1] le $last_day;
}

sub _date ($date) {
    my ( $y, $m, $d ) = $date =~ /\A([0-9]{4})-([0-9]{2})-([0-9]{2})\z/a or die "not a date: $date\n";
    return DateTime->new( year => $y, month => $m, day => $d );
}

sub _plus_days ( $date, $days ) { _date($date)->add( days => $days )->ymd }

# Part $k (from 0): the first date, then part two ($step months on, 'limit'
# keeping the day or the month's last), then whole steps from part two.
sub _month_part ( $first, $step, $k ) {
    return $first unless $k;
    my $second = _date($first)->add( months => $step, end_of_month => 'limit' )->ymd;
    return _date($second)->add( months => $step * ( $k - 1 ), end_of_month => 'limit' )->ymd;
}

1;
