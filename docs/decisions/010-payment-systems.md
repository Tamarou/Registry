# ABOUTME: Architecture Decision Record for offers as combinations of payment systems, for every seller.
# ABOUTME: Decides the composition model only; recurring billing, pause, moves, overage and layaway are later decisions.

# ADR 010: Payment Systems

**Status:** Accepted 2026-12-22, at revision `fe5fbf02`, through crochet:assess (converged in round 4). Minute: `docs/assessments/010-payment-systems.md`.

**Date:** 2026-12-22

**Depends on:** ADR 009.

**Asked:** whether tenants have monthly memberships (they don't), during the
ADR 009 design.

**perigrin's rulings** (2026-12-22, his words where quoted):
- "revenue share, recurring fee (membership), single time fee, and potentially
  barter/trade are all 'payment systems' that can be mixed and matched into an
  offer".
- "tenants use the same offer / price ops infrastructure for building offers for
  their products/services that we use for building tenant offers".
- A tenant membership is "a monthly price, revenue share, and a set of defined fees
  for usage". Solo is "a 0/mo membership but that could change".
- Authoring is workflows.

His rulings on what builds on the model (pause, moves, overage, layaway) are in
the design. They bind the later decisions, and this ADR decides none of them.

Everything else here is the author's design built on those rulings.

Design: `docs/superpowers/specs/2026-12-22-payment-systems-design.md`.

---

## Context

A version's payment plans are alternatives. Each holder picks one (one-time,
percentage of sales or instalments), and it is recorded as
`entitlements.payment_plan_id`. A version can already carry a price, a share
plan and usage terms; Solo does. But two things are missing:
- The price's meaning, once or each month, is not a stored term. It follows from
  the chosen plan's kind and from what signup's page says.
- A price and a share cannot both apply to one holder as distinct charges.

So a registration fee plus a membership, or a paid tier, cannot be expressed.

The first draft of this ADR was six decisions in one, several resting on Stripe
behaviour stated wrongly (assessment round 1). This ADR keeps the model. The
rest arrives as separate decisions, each with its Stripe behaviour checked.

## Decisions

1. **A version carries payment systems, and every system applies to every
   holder.**
   - The kinds are `revenue_share`, `recurring` and `fixed_price`.
   - Usage stays on meters and allowances, unchanged.
2. **A buyer chooses only among one system's options.**
   - `fixed_price` offers `in_full` or `instalments`. An instalment option has a
     fixed count and a fixed total.
   - An open-ended schedule is a recurring fee.
3. **Until recurring billing and paid overage are decided, publishing refuses
   what Registry cannot collect:**
   - a recurring fee above $0;
   - a meter price above $0;
   - a fixed price combined with any other system.
4. **What an entitlement is follows from its version's systems:**
   - A version with a fixed price is bought, by paying then being granted, and
     may be held many times (seats).
   - A version without one is accepted, and is held once at a time per holder
     (a membership).

   No code asks for an offer's name to decide this.
5. **Today's plans map onto systems:**
   - one-time → a fixed price paid in full;
   - instalments → that fixed price's instalment option;
   - percentage of sales → a revenue share, plus a monthly recurring fee at the
     version's price.

   Signup already shows a share version's price as a monthly amount ("$0/month
   plus 2.5% of what you collect"), so the fee is a term its holders accepted.
   A share version priced above $0 is refused, as Decision 3 requires.

   A version offering a share *or* a price as alternatives has no equivalent
   combination, so it is refused, not converted.
6. **Every published version in every schema is re-expressed in place.**
   - Each holder's money and grants are unchanged.
   - It uses ADR 009's named exception: no version is published, no holder moves.
   - The old plan columns go in a later contract.
7. **Every workflow that publishes an offer authors systems.** That is
   `offer-publishing`, and also the setup workflows that publish through the
   same step.

## Consequences

- Solo reads as what it is: a $0 membership with a 2.5% share and its usage
  limits.
- **Nothing new becomes publishable under this decision.** Publish still allows
  only what it allows today: a fixed price alone, or a share and usage with a $0
  monthly fee. What it buys is stored terms (what each charge is and when it
  recurs), which the later decisions build on. The first new offer, a paid tier,
  comes with recurring billing.
- Every reader of payment plans moves to systems.
- The later decisions, in order:
  - recurring billing;
  - pause while unpaid;
  - moving between versions;
  - paid overage;
  - layaway.
