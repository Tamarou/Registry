# ABOUTME: Pins the invoice fields instalment matching reads to the Stripe API version Registry is pinned to.
# ABOUTME: Raising the version in Service/Stripe.pm fails here until the reads, and this table, are updated.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Mojo::File qw(path);

# Per pinned version: where an invoice names its subscription, its payment intent and its charge,
# and the source that reads them. From 2025-03-31.basil the subscription moves to
# parent.subscription_details.subscription and the intent and charge to invoice.payments.
#
# What the client pins is the version of the invoices it fetches (the reconcile job's list_invoices).
# Webhook payloads follow the API version of the Connect endpoint, which is set in the Stripe
# dashboard, not the client's pinned version: raising either needs the reads here checked, and the
# endpoint's version is checked there, not by this test.
my %READS = (
    '2024-12-18.acacia' => {
        subscription   => [ 'lib/Registry/Controller/Webhooks.pm', q{$event->{data}{object}{subscription}} ],
        payment_intent => [ 'lib/Registry/DAO/Payment.pm',         q{$invoice->{payment_intent}} ],
        charge         => [ 'lib/Registry/Job/InstalmentReconcile.pm', q{$invoice->{charge}} ],
    },
);

my ($version) = path('lib/Registry/Service/Stripe.pm')->slurp =~ /field\s+\$api_version\s+:param\s*=\s*'([^']+)'/
    or BAIL_OUT('no default api_version found in Service/Stripe.pm');

ok $READS{$version}, "the pinned API version $version has its invoice reads pinned here"
    or diag "Stripe API version changed to $version: update instalment matching (Webhooks.pm invoice.subscription, "
        . 'Payment.pm invoice.payment_intent, InstalmentReconcile.pm invoice.charge) for it, then add it to %READS in this test';

for my $field ( sort keys %{ $READS{$version} // {} } ) {
    my ( $file, $read ) = @{ $READS{$version}{$field} };
    ok index( path($file)->slurp, $read ) >= 0, "$file reads the invoice's $field as $read";
}

done_testing;
