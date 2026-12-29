# ABOUTME: The one place that answers which platform terms a tenant holds: its in-effect platform entitlement's version, plan, rate and refund policy.
# ABOUTME: No Free fallback: a tenant with no platform entitlement in effect is refused, naming the tenant.
use 5.42.0;
use experimental 'signatures';

package Registry::PriceOps::PlatformTerms;

use Exporter 'import';
our @EXPORT_OK = qw(platform_terms_for_tenant platform_terms_for_tenants
                    platform_entitlement_terms platform_version_terms rate_fraction
                    platform_offers_to_tenants $SOLO_OFFER_ID);

use Mojo::JSON qw( from_json );
use Registry::DAO::OfferVersion;

# The resource a tenant's platform entitlement buys; named, never a plan name.
my $PAYMENT_PROCESSING = 'payment processing';

# Solo, the offer signup preselects: the bootstrap seed's fixed offer id
# (bootstrap-platform-offers), never its name or its place in the listing.
our $SOLO_OFFER_ID = '00000000-0000-0000-0002-000000000001';

# platform_terms_for_tenant($db, $tenant_slug) -> terms
#
# The tenant's platform terms now: platform_entitlement_terms at now(). The
# single source for the charge-time rate and every reader that shows it.
sub platform_terms_for_tenant ( $db, $tenant_slug ) {
    return platform_entitlement_terms( $db, $tenant_slug );
}

# platform_entitlement_terms($db, $tenant_slug, $at = now)
#   -> { id, plan_id, name, amount_cents, fraction, refund_policy }
#
# The terms of the tenant's platform entitlement to payment processing in
# effect at $at: the stamped offer version's id and accepted payment plan's
# id, the offer's name, the version's price, the plan's fraction and the
# version's refund policy. Read from registry only: a tenant schema's cloned
# entitlements cannot name a real tenant. Dies naming the tenant when none is
# in effect -- absence is not zero, and there is no fallback to Free or to 0.
sub platform_entitlement_terms ( $db, $tenant_slug, $at = undef ) {
    $db = $db->db if $db isa Registry::DAO;
    my $row = Registry::DAO::OfferVersion->platform_terms_row_for_tenant( $db, $tenant_slug,
        $PAYMENT_PROCESSING, $at );

    die _holds_no_entitlement( $tenant_slug, $at ) unless $row;

    return _entitlement_terms( $row, "the platform entitlement of tenant '$tenant_slug'" );
}

sub _holds_no_entitlement ( $tenant_slug, $at = undef ) {
    return "Tenant '$tenant_slug' holds no platform entitlement to $PAYMENT_PROCESSING in effect"
      . ( defined $at ? " at $at" : '' ) . " - there is no fallback to Free or to 0.\n";
}

# platform_terms_for_tenants($db, @tenant_slugs) -> { slug => { terms => $terms } | { error => $message } }
#
# platform_terms_for_tenant for many tenants in ONE query, for the screens that
# list every tenant. Each slug gets the terms the single resolver would give it
# now, or the message it would die with, so one tenant's unreadable terms never
# hide another's. No fallback here either: an error is returned, not defaulted.
sub platform_terms_for_tenants ( $db, @tenant_slugs ) {
    $db = $db->db if $db isa Registry::DAO;
    return {} unless @tenant_slugs;

    my $rows = Registry::DAO::OfferVersion->platform_terms_rows_by_slug( $db, $PAYMENT_PROCESSING );
    return +{
        map {
            my $slug = $_;
            my $row  = $rows->{$slug};
            my $terms = $row && eval { _entitlement_terms( $row, "the platform entitlement of tenant '$slug'" ) };
            $slug => $terms
              ? { terms => $terms }
              : { error => $row ? $@ : _holds_no_entitlement($slug) };
        } @tenant_slugs
    };
}

# error_in_words($error) -> text
#
# What a page may say of an $error that this module gave for a tenant: its own sentence, without the file and the line that
# Perl adds. Any other error, such as the database's or a parser's, may hold a query, and none of it is said.
sub error_in_words ($error) {
    return 'Registry could not read them.' unless $error =~ /\A(?:Revenue-share percentage |No refund policy |Tenant ')/;
    return $error =~ s/ at .+ line \d.*//sr =~ s/\s+/ /gr =~ s/ \z//r;
}

# platform_version_terms($db, $offer_version_id, $payment_plan_id)
#   -> { id, plan_id, name, amount_cents, fraction, refund_policy }
#
# The terms of a payment-processing offer version and one of its payment
# plans, superseded or not: a payment stamps both, and its refund resolves
# backwards from them.
sub platform_version_terms ( $db, $offer_version_id, $payment_plan_id ) {
    $db = $db->db if $db isa Registry::DAO;

    my $row = Registry::DAO::OfferVersion->platform_terms_row( $db, $offer_version_id, $payment_plan_id,
        $PAYMENT_PROCESSING );

    die "Offer version '$offer_version_id' with payment plan '$payment_plan_id' is not "
      . "a $PAYMENT_PROCESSING version and plan.\n"
        unless $row;

    return _entitlement_terms( $row, "offer version '$offer_version_id'" );
}

# platform_offers_to_tenants($db)
#   -> [ { id, offer_id, plan_id, name, amount_cents, currency, fraction, refund_policy } ]
#
# The platform's current published offers to tenants, cheapest first: each
# registry payment-processing version with a percentage-of-sales plan and
# without the holder_is_offerer condition, which marks the platform's offers
# to itself. Registry only: a studio's own offers live in its own schema.
# Only versions with no price: signup takes no card, so it cannot be paid for
# one with a monthly base, and does not offer what it cannot accept.
sub platform_offers_to_tenants ($db) {
    $db = $db->db if $db isa Registry::DAO;

    return Registry::DAO::OfferVersion->platform_offer_rows( $db, $PAYMENT_PROCESSING )->map( sub ($row) {
        +{ %{ _entitlement_terms( $row, "offer version '$row->{id}'" ) }, currency => $row->{currency},
            offer_id => $row->{offer_id} };
    } )->to_array;
}

sub _entitlement_terms ( $row, $context ) {
    return {
        id            => $row->{id},
        plan_id       => $row->{plan_id},
        name          => $row->{name},
        amount_cents  => $row->{price_cents},
        fraction      => rate_fraction( $row->{fraction}, $context ),
        refund_policy => from_json( $row->{refund_policy} // 'null' )
            // die "No refund policy on $context.\n",
    };
}

# rate_fraction($raw, $context) -> decimal string
#
# The one rate rule: a fraction from 0 to 1 in whole basis points. Dies naming
# $context on anything else. Returned as an exact decimal string ("0.025"),
# never a float, so a snapshot of it is the rate itself.
sub rate_fraction ($raw, $context) {
    die "Revenue-share percentage is undefined for $context - the plan carries no "
      . "rate, so it has no revenue share to charge."
        unless defined $raw;

    # An exponent of nine digits at most keeps every count below an integer.
    die "Revenue-share percentage '$raw' is not numeric for $context - check pricing_configuration."
        unless $raw =~ /\A([-+]?)(?=\.?\d)(\d*)\.?(\d*)(?:[eE]([-+]?\d{1,9}))?\z/a;

    # Decimal digits and integer counts, never a float: the rate is 0.$digits
    # x 10^$point, with $digits stripped to its significant ones.
    my ( $negative, $digits, $point ) = ( $1 eq '-', $2 . $3, length($2) + ( $4 // 0 ) );
    $point -= length $1 if $digits =~ s/\A(0*)//;
    $digits =~ s/0+\z//;
    my $significant = length $digits;
    return '0' unless $significant;

    # The rate is a fraction, not a percent: 0.02 is 2%. A value outside [0,1]
    # is a unit mix-up (a bare "2" meaning 2%, or a dollar amount), and Stripe
    # rejects the resulting application_fee_amount at capture time. Refuse here,
    # where the message names the plan, rather than at the charge.
    die "Revenue-share percentage '$raw' is not a fraction between 0 and 1 for $context "
      . "- express the rate as a fraction (0.02 means 2%)."
        if ( $negative || $point > 1 || $point == 1 && $digits ne '1' );

    # Whole basis points, as the database holds it: a finer rate
    # dies in application_fee_cents mid-checkout, so refuse it here by name.
    die "Revenue-share percentage '$raw' has more than 4 decimal places for $context "
      . "- a rate is whole basis points (0.0125 means 1.25%)."
        if $significant > $point + 4;

    return '1' if $point == 1;
    return '0.' . '0' x -$point . $digits;
}

1;
