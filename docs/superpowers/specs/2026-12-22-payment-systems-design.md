# Payment Systems

**Status:** Accepted with ADR 010, 2026-12-22 (narrowed to the composition model in assessment round 2)
**Date:** 2026-12-22
**Builds on:** `docs/superpowers/specs/2026-12-22-platform-offer-tooling-design.md` (ADR 009)
**Decided in:** https://claude.ai/code/session_01V7rs98q3bwA7Cs9ZBpVuL5

## Intent

Today a buyer chooses exactly one of an offer version's payment plans: one-time,
percentage of sales, or instalments. Real offers combine charges:

- **Solo** is $0 a month, a 2.5% share of sales, and fees for usage beyond
  allowances.
- **A Pro tier** anchors Solo with a monthly price, a lower share and higher
  limits.
- **A tenant's camp** might charge a registration fee plus a monthly membership.

The model cannot express the second or the third. It expresses the first only
by convention: Solo's "$0 a month" is signup's wording, not a stored term. This design makes an offer a combination
of **payment systems**, for every seller: the platform selling to tenants, and
tenants selling to families.

## perigrin's rulings (2026-12-22, his words where quoted)

- **Payment systems combine.** "revenue share, recurring fee (membership), single
  time fee, and potentially barter/trade are all 'payment systems' that can be
  mixed and matched into an offer."
- **One infrastructure.** "tenants use the same offer / price ops infrastructure
  for building offers for their products/services that we use for building
  tenant offers"; family memberships and tenant memberships alike.
- **A tenant membership** is "a monthly price, revenue share, and a set of defined
  fees for usage". Solo is "currently a 0/mo membership but that could change". Pro
  or Premium has "a monthly charge with higher default limits" and a different
  revenue split.
- **Cycles.** A move down "takes effect at the end of the paid cycle … it may not be a
  month". A move up is immediate. Existing holders keep what they agreed to
  (ADR 009).
- **Unpaid is paused until paid.** "Any metered usage that we bill for stops …
  they stop being able to run workflows basically". Which workflows stay exempt
  "if they aren't paid for" is defined in the offer creation workflow. Sign-in
  emails and paying the platform invoice run as the platform tenant, so they are
  never the tenant's usage.
- **Usage beyond an allowance** is sold per unit, in packs, or both. "Verification is
  required for being allowed to purchase overage packs for email." Paid overage is
  "not gonna be part of the initial solo".
- **Fixed prices** may offer instalments (access at once) and layaway (access when
  paid); "both options should be available", each the seller's option when setting
  up the price. Instalments risk being "backdoor memberships".
- **Authoring is workflows.** The authoring screens are the `offer-publishing`
  workflow, which "should make them easy to rebuild".

## Scope

This design decides the composition model, and nothing after it. Round 1 of the
assessment showed the first draft was six decisions in one, several resting on
Stripe behaviour stated wrongly. The rulings above stand. What builds on the
model is listed under "Later decisions", with what round 1 found, and each will
get its own ADR.

## Goals

1. The model holds any combination of `revenue_share`, `recurring` and
   `fixed_price`, with usage terms (meters and allowances, as today). Until the
   later decisions, publish allows only a fixed price alone, or a share and usage
   with a $0 monthly fee: the shapes publishable today, now as stored terms.
2. The same model, tables and authoring steps serve platform→tenant and
   tenant→family.
3. Every published version, in every schema, is re-expressed in the new shape
   with each holder's money unchanged and no holder moved.
4. Every workflow that publishes an offer authors systems.

## Non-goals

- Charging a recurring fee above $0 (recurring billing is a later decision).
- Pause, moves, paid overage and layaway (later decisions).
- Barter, taxes, coupons, discounts and trials.

## Anti-goals

- **A buyer's price, share or limits change without their accepting**
  (ADR 009).
- **Instalments that never end.** An open-ended schedule is a recurring fee and
  is authored as one, never as instalments.
- **Pricing knowledge in code.** No code branches on an offer's name or a
  system's values. Code asks the version what it carries.
- **An authorable charge Registry cannot collect.**

## The model

### Payment systems

A version carries payment systems, one row each. Every system applies to every
holder of the version. None is chosen.

| Kind | Terms | Collected today |
|---|---|---|
| `revenue_share` | `fraction` | as the application fee on each of the holder's own sales, as Solo's share is now |
| `recurring` | `price_cents`, `currency`, cycle | nothing to collect: until recurring billing is decided, publish refuses any price but 0 |
| `fixed_price` | `price_cents`, `currency` | at acceptance, or through its chosen option, as one-time and instalment plans are now |

Until recurring billing and paid overage are decided, publish also refuses a
meter priced above 0 (the billing sweep cannot bill one,
`MeterBillingSetup.pm:207-210`). It also refuses a `fixed_price` combined with
any other system, because no path collects a price from an accepting holder.

### What an entitlement is

What kind of entitlement a holder gets follows from its version's systems:

| Version carries | How it is entered | How many at once |
|---|---|---|
| a `fixed_price` | bought: payment, then grant (as one-time and instalment plans are now) | many (seats) |
| no `fixed_price` | accepted (`Entitlement->accept`, as share plans are now) | one per holder per offer (a membership) |

This replaces deciding by the one chosen plan's kind.

Usage stays on `offer_version_meters` and the version's allowances, unchanged.

### Buyer options

A buyer chooses only among one system's options, and the entitlement records the
choice per system.

| System | Options |
|---|---|
| `fixed_price` | `in_full`; `instalments` (`count`, `cadence`, `surcharge_pct`). An instalment option has a fixed count and a fixed total. |
| `recurring` | one cycle, monthly, until recurring billing decides the others |

A system with one option needs no choice.

### Mapping from today

| Today | Becomes |
|---|---|
| `one_time` plan | a `fixed_price` system (the version's `price_cents`), option `in_full` |
| `instalments` plan | that system's `instalments` option |
| `percentage_of_sales` plan | a `revenue_share` system, plus a `recurring` system, monthly, at the version's `price_cents` |

An entitlement's `payment_plan_id` becomes its choice on the matching system.

Today a version's plans are alternatives. One that offers a share *or* a price
as alternatives has no equivalent combination, so the re-expression refuses it.
It does not make both apply. (Whether any exists is the migration's first
check.) A share version priced above $0 is refused too: it would be a recurring
fee Registry cannot collect.

A share version's price is its monthly fee because signup already presents it
that way. `TenantPayment` passes it as `monthly_amount`, and the signup page
reads "$0/month plus 2.5% of what you collect". The fee and its cycle are terms
its holders saw.

### Re-expression

- **What it covers:** one expand migration re-expresses every published version,
  in `registry` and in every tenant schema. That includes Solo, the platform's
  offers to itself (run rights, `operator`) and tenants' own offers.
- **Solo**, by the mapping (no rule names it), becomes a `recurring` system at $0
  per month plus a `revenue_share` of 0.025, with its meters and allowances
  unchanged. Platform payment processing becomes a $0 monthly fee plus a 0 share
  by the same row.
- **Guard:** for every holder, what it pays and what it is granted are the same
  before and after.
- **The exception it uses:** ADR 009 Decision 3's named exception. It publishes
  no version and moves no holder.
- **What stays the same:**
  - Solo's re-expressed recurring system carries no missed-payment term, because
    none exists yet.
  - Allowances inside `policies` are left as published.
- **Contract:** `offer_version_payment_plans` and `entitlements.payment_plan_id`
  go in a later PR, once every reader has moved.

### Authoring

Every workflow that publishes through `PublishOfferVersion` authors systems:
`offer-publishing`, `session-setup` and `in-studio-class-setup`. Their price and
plan steps become a step per system (revenue share, recurring, fixed price with
its options). The policy steps stay. ADR 009's copy-forward copies every system
and option.

## Constraints

- **ADR 003.** Direct charges go on the seller's account, the share is the
  application fee, and Stripe is the source of truth.
- **ADR 005 §7c.** Fee rounding is unchanged, because no new charge kind is
  collected.
- **ADR 009.**
  - There is one grants rule, and this design does not change it.
  - Holders keep their terms.
  - The migration exception applies.
- **Migrations and SQL.** Migrations are expand/contract, and there is no SQL
  outside the DAO.

## Later decisions

Each needs its own ADR. perigrin's rulings above still bind each one. Round 1
found the following, recorded here so that work starts from it.

1. **Recurring billing** (a price above $0, cycles).
   - Metered prices are monthly. On the pinned API all items of a subscription
     share one interval, so a weekly or yearly fee can't join the existing
     metered subscription.
   - A paid fee needs a card, and signup takes none.
2. **Pause while unpaid.**
   - What happens after retries fail is the account's Dashboard setting: cancel,
     unpaid, past due or pause. On a tenant's Standard account that setting is
     the tenant's own.
   - By default Stripe returns to `active` when only the latest invoice is paid.
   - Still to rule: whether paused cycles are owed.
   - A pause is a fact about one entitlement, and it needs a history (from T1 to
     T2), so it isn't a flag on the version-level grants rule.
   - Sign-in on a tenant's site is sent and metered as that tenant
     (`Controller/Auth.pm:115-142`), which contradicts the ruling's premise.
3. **Moving between versions.**
   - `create_prorations` collects nothing until the next invoice, while a lower
     share would apply at once.
   - A scheduled move down can meet ADR 009's refusal of a version that is no
     longer current. Does acceptance pin the version?
4. **Paid overage.**
   - A graduated tier can't count what Registry's allowances count: labels,
     `lifted_by`, per-holder counting, bulk-only.
   - A lifetime allowance would be free again every period.
   - With packs and per-unit together, pack units would be billed twice.
5. **Layaway.**
   - Pausing a schedule doesn't hold its clock.
   - A new entitlement state touches every `state = 'active'` reader.

## Left to the builder

- Table and column names.
- The step templates, within the design system.
- How the payment-plan readers are sequenced onto systems across PRs.
