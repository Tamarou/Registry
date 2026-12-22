# Payment Systems

**Status:** Draft for crochet:assess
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

The model can express none of these. This design makes an offer a combination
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

## Goals

1. An offer version combines any of:
   - revenue share;
   - recurring fee;
   - fixed price (in full, instalments, layaway);
   - usage (allowance, then a hard stop or overage per unit or in packs).
2. The same model, tables, workflow and Stripe paths serve platform→tenant and
   tenant→family. Only who collects, and where, differs.
3. An unpaid recurring fee pauses what the entitlement grants, except the
   version's "runs while unpaid" set. Paying the owed invoices lifts the pause.
4. A move up applies at once, prorated. A move down applies at the end of the
   paid cycle.
5. Solo becomes a $0 recurring fee + 2.5% share + its existing meters and
   allowances, with identical money (a workflow-list-free shape change).
6. `offer-publishing` authors all of it.

## Non-goals

- Barter or trade. The design leaves room for it (a new system kind), and builds none.
- Paid overage on Solo. Solo keeps its hard 200-email stop (ruling).
- Taxes, coupons, discounts and trials.
- Currency mixing within one recurring fee.

## Anti-goals

- **A buyer's price, cycle, share or limits change without their accepting**
  (ADR 009).
- **Instalments that never end.** An open-ended or totalless payment schedule is a
  recurring fee and must be authored as one, never as instalments.
- **Pricing knowledge in code.** No code branches on a system kind's *values* or an
  offer's name. Code asks the version what it carries.
- **A pause that locks the payer out of paying.**

## The model

### Payment systems

A version carries **payment systems**, each one row of
`offer_version_payment_systems (id, offer_version_id, kind, …)`. Every system
applies to every holder of the version, and none is chosen.

| Kind | Fields | Collected |
|---|---|---|
| `revenue_share` | `fraction` | as an application fee on each of the holder's own sales (Stripe `application_fee_amount`, or `application_fee_percent` on subscriptions) |
| `recurring` | `price_cents`, `currency` | every cycle, by a Stripe subscription on the seller's account |
| `fixed_price` | `price_cents`, `currency` | once, at acceptance or through one of its options |

Usage stays where it is: `offer_version_meters` (unit prices) and the version's
allowances. What changes is that each allowance or meter now says what happens
past the allowance (§Usage).

### Buyer options

Some systems let the buyer choose how to pay. These are
`offer_version_payment_options (id, payment_system_id, kind, …)`, and the
entitlement records the chosen option per system
(`entitlement_payment_choices`).

| System | Option kinds | Fields |
|---|---|---|
| `recurring` | `cycle` | `interval` (`week`, `month`, `year`), `interval_count`. A version may offer monthly and yearly as two options, each with its own `price_cents`. |
| `fixed_price` | `in_full`, `instalments`, `layaway` | instalments: `count`, `cadence`, `surcharge_pct`. Layaway: `count`, `cadence`. Both have a fixed total. |

A system with one option needs no choice.

### Mapping from today

- **`one_time` plan:** a `fixed_price` system with an `in_full` option.
- **`instalments` plan:** an `instalments` option on that same system.
- **`percentage_of_sales` plan:** a `revenue_share` system.

The version's `price_cents` is the fixed price. Existing entitlements' `payment_plan_id`
maps to a choice.

Migration is expand then contract:
- the new tables are written alongside;
- readers move;
- `offer_version_payment_plans` and `payment_plan_id` go in a later PR.

### Usage

Each allowance gains `beyond`:

- **`stop`:** today's hard limit, and the default.
- **`per_unit`:** the meter's `unit_price_cents` past the allowance. Billed in
  arrears on the recurring subscription as a Stripe graduated tiered price: the
  first tier is free up to the allowance, the next is the unit price. A version
  without a recurring system can't sell `per_unit`; publish refuses it.
- **`packs`:** `pack_units` and `pack_price_cents`. Buying a pack is a one-time
  charge that adds `pack_units` to the holder's remaining allowance until the
  cycle ends. It's an invoice item on the subscription, or a PaymentIntent
  where there is none.

  `pack_conditions` uses the existing conditions vocabulary; email's is
  `holder_has_verified_domain`, which `lifted_by` already supports.

`per_unit` and `packs` may both be set ("both"). Packs are used first, then
per unit.

**Allowance period:** today's allowances are lifetime (Solo's 200 bulk emails).
Each allowance gains `period`: `lifetime` (today's) or `cycle` (it resets each
recurring cycle; this needs a recurring system).

### Runs while unpaid

Each version can carry a set of resources (`offer_version_unpaid_resources`:
resources, run rights or bundles) that its grant keeps while the entitlement is
paused. It is authored in `offer-publishing`, and empty means everything
pauses.

### Pausing

- **Owed invoices are already tracked.** Entitlements record each failed Stripe
  invoice they owe (`Entitlement` owed invoices, the missed-payment policy:
  keep and owe, end, or grace).
- **A recurring system's missed-payment policy is `pause`.** It is new, and the
  default for recurring: once Stripe's retries are exhausted (the
  subscription goes `unpaid`), the entitlement is **paused** (`paused_at` set,
  state stays `active`).
- **What a paused entitlement grants:** only its version's unpaid set.
  `grants_sql` (ADR 009) gains an "and not paused, or the resource is in the
  unpaid set" clause, so every reader gets it.
- **Lifting the pause:** paying every owed invoice clears `paused_at` (the
  existing owed-invoice clearing).
- **Metering continues** for exempt uses. Refused uses record nothing, because
  nothing was used.
- **Paying is never blocked.** Sign-in and the platform's invoice payment run as
  the platform tenant (ruling). A family paying a tenant's invoice is a
  Stripe-hosted invoice link and runs no tenant workflow.

### Who collects

| Seller → holder | Recurring and fixed price | Revenue share on the holder's sales |
|---|---|---|
| platform → tenant | platform's Stripe account, customer = tenant | n/a (the tenant's share is on the tenant's sales below) |
| tenant → family | tenant's connected account (direct charges, ADR 003) | the tenant's platform `revenue_share`, stamped at sale, as `application_fee_percent` on the subscription or `application_fee_amount` on charges (the instalment precedent, ADR 005 §7c) |

A tenant's own `revenue_share` to the platform applies to every sale the tenant
makes, recurring family memberships included.

### Moving between versions

- **Up** (a higher-priced recurring option or version): applies at once. The Stripe
  subscription is updated with `proration_behavior=create_prorations`, the
  entitlement moves at that instant, and allowances move with it.
- **Down:** scheduled. A pending move is recorded, and the Stripe subscription
  schedule's next phase is the new price at `current_period_end`. The
  entitlement moves when Stripe reports the phase change (the webhook), not when
  Registry's clock says so.
- **Up or down** is decided by comparing the recurring price per day of each
  option. Equal counts as up.
- **Tenants** move with `platform-terms-change` (ADR 009). **Families** move with
  `entitlement-change`, whose change policy already governs which moves are
  allowed.

### Layaway

- Acceptance creates the entitlement **pending** (new state `layaway`), and the
  Stripe schedule collects the parts.
- It **grants nothing until the final part is paid**, then becomes `active`
  with its `in_effect` starting then.
- **A missed part pauses the schedule.** The missed-payment policy (keep and
  owe, end, grace) applies, and ending refunds per the version's refund policy.
- **Seats:** a finite resource is held for the layaway holder (an existing hold),
  so the seat is there when paid. The hold expires with the layaway's last due
  date plus grace.

### Authoring

`offer-publishing` gets steps per system:
- a choose-systems step;
- one step per chosen system: revenue share, recurring (options), fixed price
  (options);
- a usage step (allowances with `beyond`, `period`, packs and conditions);
- a runs-while-unpaid step.

They replace `one-time-payment`, `percentage-of-sales-payment` and the
instalment-plan step. The existing policy steps stay. Copying a version forward
(ADR 009's `copy_forward_terms`) copies every system, option and usage term.

### Solo v8

One migration publishes Solo v8:
- the same money as v7: a `recurring` system at $0 per month, a `revenue_share`
  of 0.025, and v7's meters and allowances, all with `beyond: stop`;
- its unpaid set is empty;
- it moves v7 holders.

The money is identical, and this is the shape change ADR 009's migration ban
must allowlist, with a reason. Builder's call: publish v8 through
`offer-publishing` with an operator in a release step instead, and allowlist
nothing.

Each tenant gets a Stripe subscription with a $0 base and the metered items, so
recurring pricing later needs no new Stripe objects per tenant. The $0 metered
subscriptions exist already.

## Constraints

- **ADR 003:** Stripe is the source of truth for billing. Pauses, cycle ends and
  down-moves follow Stripe events, never Registry's clock.
- **ADR 005 §7c:** one-time fees round half to even, and subscription fees
  follow Stripe.
- **Migrations:** expand/contract, and no SQL outside the DAO.
- **ADR 009:** `grants_sql` is the one grants rule, and holders keep the terms
  they agreed to.

## Open for assessment

1. **Whether an allowance's `period` defaults to `cycle` for new offers.** Solo
   keeps `lifetime`.
2. **Layaway abandonment.** When a layaway ends unpaid, is the money already paid
   refunded per the refund policy, or kept? The design says per policy.
3. **Up or down by price per day.** Is this the right test when a move changes the
   share or limits as well as the price? An alternative is to let the target
   option declare it.
4. **Solo v8's route:** a migration with an allowlist entry, or published through
   the tool.

## Left to the builder

- Table and column names beyond those fixed here.
- The step templates, within the design system.
- How the existing payment-plan readers are sequenced onto systems across PRs.
