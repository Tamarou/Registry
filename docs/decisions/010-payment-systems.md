# ABOUTME: Architecture Decision Record for offers as combinations of payment systems, for every seller.
# ABOUTME: Records perigrin's rulings of 2026-12-22: revenue share, recurring, fixed price (instalments, layaway), usage; pause while unpaid.

# ADR 010: Payment Systems

**Status:** Proposed

**Date:** 2026-12-22

**Asked:** whether tenants have monthly memberships (they don't), during the
ADR 009 design.

**perigrin's rulings** (2026-12-22, his words where quoted):
- "revenue share, recurring fee (membership), single time fee, and potentially
  barter/trade are all 'payment systems' that can be mixed and matched into an
  offer".
- "tenants use the same offer / price ops infrastructure for building offers for
  their products/services that we use for building tenant offers".
- A tenant membership is "a monthly price, revenue share, and a set of defined fees
  for usage". Solo is "a 0/mo membership but that could change", and Pro has a
  monthly charge, higher limits and a different split.
- A move down takes effect "at the end of the paid cycle … it may not be a month".
- Unpaid is "paused until they pay". Billed usage stops, and the offer creation
  workflow defines which workflows are exempt.
- Overage is sold per unit and in packs ("Both"). Email packs require a verified
  domain. No paid overage on the initial Solo.
- Fixed prices may offer instalments and layaway, "Both options should be
  available".
- Authoring is the `offer-publishing` workflow.

Everything else here is the author's design built on those rulings.

Design: `docs/superpowers/specs/2026-12-22-payment-systems-design.md`.
Depends on: ADR 009.

---

## Context

A version's payment plans are alternatives: the buyer picks one of one-time,
percentage of sales and instalments. Nothing can express a price plus a share
plus usage fees, so Pro, tenant memberships and family memberships can't be
offered. Recurring billing isn't built
(`docs/architecture/priceops-model.md`, "Not yet built").

## Decisions

1. **A version carries payment systems that all apply:**
   - `revenue_share`;
   - `recurring`;
   - `fixed_price`.
   
   Usage stays on meters and allowances. Barter is a future kind.
2. **Buyer choices are options within a system:**
   - recurring cycles (week, month or year, with a count);
   - fixed-price `in_full`, `instalments` (access at once) and `layaway` (access
     when paid).
   
   Both kinds of option have a fixed count and total.
3. **Allowances say what happens beyond them:**
   - `stop` (the default);
   - `per_unit` (a Stripe graduated tier);
   - `packs` (a one-time charge, with conditions such as `holder_has_verified_domain`);
   - or both.
   
   Each allowance also has a `period`: `lifetime` or per `cycle`.
4. **Unpaid recurring pauses.**
   - Once Stripe's retries are exhausted, the entitlement is paused, and it
     grants only its version's "runs while unpaid" set.
   - The pause clause lives in `grants_sql`.
   - Paying every owed invoice lifts it.
5. **One infrastructure, two collectors.**
   - Platform→tenant charges are on the platform's Stripe account.
   - Tenant→family charges are on the tenant's connected account, with the
     tenant's stamped platform share as the application fee.
6. **Moving up is immediate and prorated.** Moving down is scheduled for the end
   of the cycle, and the entitlement moves when Stripe reports it.
7. **Solo keeps its versions.** An expand migration re-expresses each published
   Solo version as $0 recurring + 2.5% share + its usage with `beyond: stop`,
   guarded identical. It publishes no version and moves no holder (ADR 009's
   named exception).
8. **Expand then contract.** `offer_version_payment_plans` and
   `entitlements.payment_plan_id` are read alongside the new tables, then
   dropped in a later PR.

## Consequences

- Pro, tenant memberships and family memberships become authorable with no code
  change.
- Every reader of payment plans (checkout, refunds, instalments, fee calculation)
  moves to payment systems.
- Stripe subscriptions exist for every recurring holder. The $0 metered
  subscriptions become the base for platform memberships.
- Open questions go to assessment: allowance period default, layaway abandonment,
  and the up/down test.
