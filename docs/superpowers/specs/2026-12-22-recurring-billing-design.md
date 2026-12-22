# Recurring Billing Design

**Date:** 2026-12-22
**Status:** Draft, for perigrin's approval
**Builds on:** ADR 009 (platform offer tooling), ADR 010 (payment systems). It
ships together with ADR 010's model. It covers ADR 010's later decisions 1
(recurring billing), 2 (pause while unpaid) and 3 (moving between offers).
Paid overage (4) and layaway (5) stay later.

## Intent

A Registry offer can charge a monthly fee that Registry collects. The same
machinery serves both sides:

- **Platform → tenant.** A Pro tier: a monthly fee, a lower revenue share, and
  higher limits, sold beside Solo as its anchor.
- **Tenant → family.** A studio's monthly membership.

perigrin's rulings, which bind this design:

- A tenant membership is a monthly price, a revenue share, and fees for usage.
- Solo is a $0 membership, but that could change.
- There are no free trials.
- When unpaid, a holder is paused until they pay. Metered usage stops, and so
  do workflow runs, except the workflows the offer lists as exempt.
- A move down takes effect at the end of the paid cycle.
- One infrastructure serves platform→tenant and tenant→family.
- **Pro is not enabled yet** (2026-12-22), but it must be proven possible.

There are no production tenants, so nothing needs compatibility with what is
stored today. Pre-alpha rules apply.

## Goals

1. Publishing accepts a `recurring` fee above $0 on any offer, platform or
   tenant, with a monthly cycle.
2. Buying a version with a fee collects a card and charges the first month
   before the grant. This applies to tenant signup and to a family's checkout.
3. A tenant can change platform offer. Moving up takes effect at once, with the
   difference charged now. Moving down takes effect at the end of the paid
   month.
4. A holder whose fee payment fails is paused until it is paid. While paused,
   only the offer's exempt workflows run. Paused months are not owed.
5. Proven by tests, without enabling Pro:
   - **Platform.** A test publishes a Pro version as the registry tenant. A
     tenant then signs up into it, upgrades from Solo, downgrades back, fails a
     payment, is paused, pays and resumes.
   - **Tenant.** A test tenant builds a monthly membership through its own
     offer-publishing workflow. A family buys it, fails a payment, is paused,
     pays and resumes.
   - **Seeds.** The seeded database offers only Solo at signup.

## Non-goals

- **Enabling Pro.** No Pro version is seeded. Turning Pro on is an operator
  publishing one through offer-publishing (ADR 009), with no code or flag
  involved.
- **Cycles other than monthly.** Publish refuses them. Adding them is approach
  B below, done when someone wants a yearly plan.
- **Paid overage and layaway.** These are ADR 010's later decisions 4 and 5.
  Publish still refuses a meter priced above 0.
- **A family switching between a studio's memberships.** The move operation is
  generic, but only the tenant's platform-plan change gets a workflow now.
- **Free trials.** These are ruled out.

## Anti-goals

- **Any switch, flag or config that hides Pro.** "Not enabled" means not
  published, nothing else.
- **A charge Registry authors but cannot collect.** This is ADR 010's rule,
  which still holds for everything this design does not open.
- **Registry keeping its own billing clock or retry schedule.** Stripe Billing
  owns invoices, retries and proration. Registry owns entitlements and pause.
- **Mocks of Registry's own code in the tests.** The Stripe paths run against
  Stripe test mode in CI, as the instalment tests do.

## Approaches

| | Approach | Trade-off |
|---|---|---|
| **A (chosen)** | The fee is an item on the holder's one subscription per entitlement, the one `MeterBillingSetup` already makes for meters, now also made at purchase and for families | One monthly invoice per holder (fee plus usage), built on code and tests that exist. Monthly only, because every item on a subscription shares one interval. |
| B | A second subscription per holder just for the fee | Other cycles become possible later, at the cost of two invoices, two pauses and two moves per holder |
| C | Registry runs the cycle and charges the saved card off-session, as instalments do | Full control, but it rebuilds proration, retries and invoices, which is the most money-handling code |

perigrin chose A (2026-12-22).

## Design

### 0. Where it sits

ADR 009 and ADR 010 are accepted but not built. This work is the third plan in
one chain: ADR 009's plan, then ADR 010's, then this. It depends on:
- ADR 009's grants rule in the database;
- ADR 009's accept (`Tenant->move_platform_terms`);
- ADR 010's systems.

(Builder check: none of these exists in code today.)

### 1. Model and publish (amends ADR 010)

- **Decision 3:** publish allows a `recurring` fee above $0, and the cycle must
  be `month`. Still refused: a meter priced above 0, and a `fixed_price`
  combined with another system. A tenant's offer to families carries no meters
  in this release.
- **Decision 6:** with no production data, the plan columns are replaced
  outright in one migration, not re-expressed now and dropped later. The seeds
  (Solo, platform payment processing) are rewritten in the new shape.
- **Exempt resources.** A version lists the resources it grants that stay
  granted while a holder is paused. These can be run rights (`run:<slug>`) and
  metered resources such as `email_sends`. The list is a stored term, set when
  the offer is authored, and may name only what the version grants.

### 2. Buying a version with a fee

- **Collecting the card.** Card collection reuses the checkout pattern that
  already exists: a Payment Element confirming a PaymentIntent by its client
  secret (`OneTimePayment.pm`, `Payment.pm`). For a fee, Registry creates the
  subscription with `payment_behavior: default_incomplete`. The client secret
  comes from its first invoice's PaymentIntent.
  - Which account: the platform account for platform offers; the tenant's
    connected account (`Stripe-Account`) for a tenant's.
  - Items: the fee price plus the version's metered prices.
  - Not a hosted Checkout Session. Tests can then confirm the payment server
    side, as `Test::Registry::StripeConfirm` already does. (Builder check.)
- **Fee prices.** Each fee gets a Stripe Price: monthly, licensed, quantity 1.
  It is made by the same sweep that makes meter prices, found by its key before
  it is created, and stored on the version's system.
- **The grant follows the paid first invoice.** On `invoice.paid` for that
  subscription's first invoice, the entitlement is created and records the
  subscription. A subscription still incomplete when Stripe expires it grants
  nothing.
- **The platform's share on a tenant's sales.** A tenant's subscription carries
  `application_fee_percent` equal to the share in the tenant's platform terms.
  When those terms change (section 3), the tenant's live subscriptions and
  instalment schedules get the new percentage from the move on. *(My call: the
  new share applies to every charge after the move.)*
- **Tenant signup** keeps today's cardless accept for a $0 version. For a
  version with a fee:
  - Everything provisioning can refuse is checked, and the subdomain and the
    day's place are held, before the card is charged.
  - The tenant row, and so its Customer, is made first, in a pending state,
    and provisioned when the invoice is paid.
  - If provisioning still fails after payment, the payment is refunded and the
    person is told. *(My call.)*
- **Families** get a Customer on the studio's connected account, made at their
  first fee purchase. The meter machinery is extended so that:
  - a family-held subscription is ended when its entitlement ends (refund,
    dispute, move or expiry);
  - a deleted family subscription ends the entitlement.

  Today all of that machinery assumes a tenant holder (builder check).

### 3. Moving between offers (platform plan change)

A subscription belongs to one entitlement, keyed by `metadata[entitlement_id]`
as today. A move from E1 to E2 hands the subscription to E2: Stripe's metadata
and Registry's row change together. So `cancel_ended` never cancels a
subscription that was handed on, and `make_subscriptions` never makes a second
one.

- **From $0 to a fee** (Solo to Pro): this is a purchase, as in section 2.
  - A new subscription is made with the card, for E2.
  - On its paid first invoice, E1 ends and E2 starts.
  - E1's $0 subscription is cancelled by the existing sweep.
- **From one fee up to a higher one:**
  - The subscription is handed to E2 and its items swapped, with
    `proration_behavior: always_invoice`.
  - E2 starts when that invoice is paid.
  - If the payment fails, the swap is reverted and E1 stays.
- **Moving down** (to a lower fee or to $0) uses a Stripe subscription
  schedule. Its next phase, at the current period's end, holds the lower
  version's items. Registry keeps no clock of its own.
  - The version is the one accepted at that moment, so acceptance pins it.
  - When Stripe starts the new phase, the webhook ends E1, starts E2 and hands
    the subscription over.
  - Cancelling before then releases the schedule.
- **The tenant's workflow.** A platform-plan-change workflow lists the current
  platform versions, shows what changes and when, and accepts. Accepting is
  ADR 009's accept, across offers.

### 4. Paused while unpaid

- **When it starts.** The first failed payment of a fee invoice
  (`invoice.payment_failed`) starts a pause on that entitlement. A pause is a
  dated period (from T1, until T2 or open), not a flag.
- **What it does to grants.** A paused entitlement grants only its exempt
  workflows. The condition goes in ADR 009's grants rule, not in "in effect",
  so the meter sweep never cancels a paused holder's subscription.
- **Paused months are not owed.** While paused, the subscription has
  `pause_collection: { behavior: void }`, so Stripe voids each new invoice.
  Usage during the pause is not billed.
- **Resuming.** The holder pays the failed invoice, either through Stripe's
  retry or a "pay now" link on their dashboard. On `invoice.paid`, Registry:
  - ends the pause;
  - clears `pause_collection`;
  - sets `trial_end` one month from now, with no proration.

  The paid invoice then covers the month from resume, and the next charge falls
  a month later. Without the trial, a reset billing anchor would charge a
  second full month at once on the pinned API's billing mode. *(Builder check;
  proven on a test clock.)*
- **When Stripe ends the subscription.** What happens after retries run out is
  a Stripe Dashboard setting, with no API.
  - On the platform account, an operator sets it to leave the subscription
    past due. This is a documented setup step, and it is set the same way on
    the CI test account.
  - On a studio's Standard account the setting is the studio's own. If it
    cancels, `customer.subscription.deleted` ends the entitlement.

  This is new: today that event only stamps the meter subscription as ended,
  and on Connect it is read as an instalment cancel. Pause itself does not
  depend on this setting, because it starts at the first failure.
- **What a paused holder can still do depends on the offers in effect.**
  (perigrin, 2026-12-22.) A pause removes only the paused entitlement's grants,
  except those it lists as exempt. Anything another in-effect entitlement grants
  still works: the holder's other offers, and a family's own membership with
  the studio. No rule names a site, a tenant or a workflow. Two changes follow:
  - Every metered action checks the grants before it acts, as workflow runs do
    through `can_run`. That includes sending email, and so tenant-site sign-in
    (`Controller/Auth.pm:115-142`) and connector tool calls. Today these are
    recorded but never blocked (`MeteringEvent.pm:44-46`). Server-started
    (`system`) runs are checked too.
  - Shipped Solo and Pro versions list, as exempt, what a paused studio should
    keep doing. Which entries those are is set when each version is published,
    not in code. The tests publish a Pro version that exempts sign-in emails
    and assert that a paused studio's families can still sign in and nothing
    else.

### 5. Tests

These run as live Stripe tests in CI, in test mode.

- **Test clocks** advance the cycles: the renewal, the scheduled downgrade, and
  resume.
  - Card `4000000000000341` (it attaches, then charges fail) drives the failed
    payment.
  - Payments are confirmed server side, as existing live tests do.
- **Outside CI**, tests use `local *Registry::Service::Stripe::*_async`
  stand-ins. That is the only mocking: Stripe, never Registry.
- **The two journeys** from Goal 5 are user-journey tests driving the real
  workflows.
- **A seed test** pins that signup offers Solo only.

## Constraints

- Perl 5.42 and Object::Pad.
- No SQL outside `lib/Registry/DAO`.
- Migrations go through sqitch.
- 100% of tests pass.
- Stripe live tests run only in CI. Never use or print a live key.
- The pinned Stripe API version stays as it is. All items on a subscription
  share one interval.
- Stripe is the source of truth for billing: each object is found by key or
  metadata before it is created.

## Left to the builder

- Table and column names (the pause history, scheduled moves, the fee price id,
  exempt workflows).
- How the payment page waits for the webhook.
- Whether the subdomain and place hold has a timeout.
- The step templates, within the design system.
- How the work splits into PRs.
