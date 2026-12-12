# Metering (PriceOps step 9) — design

**Status:** approved by perigrin, 2026-12-05.
**Base:** `main` at edbdcd6 (priceops-step-8 merged). Where this document and
current `main` disagree about how something works today, `main` wins.
**Parent spec:** `docs/superpowers/specs/2026-11-21-priceops-model-design.md`
(branch `docs/priceops-model-design`), "Metering" and "Order of work" step 9.

## Intent

PriceOps pillar 3: everything that might one day be charged for is recorded,
including what is free today, because usage that was never recorded cannot be
backfilled. perigrin's addition on top of the parent spec: **we don't charge
yet, but charging must not need code.** When the platform decides to charge for
email or workflow runs, that is a new Solo version with a non-zero unit price,
published like any offer version. So step 9 builds the whole path to Stripe now
and prices it at $0.

Step 9 also turns the unverified-tenant email cap into an entitlement check on
the meter, with the rule perigrin set: **200 bulk emails in total, lifted by a
verified domain.**

perigrin chose to do step 9 before the Claude connector (phase-1 plan parked at
ca2a6f1 on the local `connector` branch). The connector's tool calls become a
metered use when it is built; this design leaves room for that.

## Goals

- Every email sent and every workflow run started is recorded against the
  entitlement that allowed it, in the same transaction as the use.
- The record can be read synchronously, so a request can be refused at a limit.
- Every tenant on Solo is a Stripe Customer on the platform account with a $0
  metered subscription; every recorded use on a metered version reaches Stripe
  exactly once as a meter event.
- Charging later is publishing a Solo version with a price per unit, plus
  collecting a card when a tenant accepts it. No code change.
- Our totals and Stripe's agree, and a test proves it.
- Unverified tenants can send 200 bulk emails in total; a verified domain lifts
  the limit; the studio is told at the moment it hits the limit.

## Non-goals

- Charging anyone. Every unit price is $0.
- AI token metering. Registry runs no AI itself yet.
- A studio metering its own families. The model is generic (see Rules), so it
  needs no code later, but no screen or workflow for it is built here.
- A card-collection flow for metered charges. That arrives with the first
  priced version.
- Usage-based pricing in `Entitlement->quote`. The quote path does not read
  meters (parent spec, `applies_to` discussion).

## Anti-goals

Any of these makes step 9 a failure even if it works:

- **A use is lost**: a sent email or a started run with no event.
- **A use is counted twice**, by us or by Stripe.
- **A Stripe outage stops a studio**: no send, run or checkout waits on Stripe.
- **Anyone is charged.**
- **A plan name, version number or `plan_type` in an application branch.** Code
  asks "which meters does this entitlement's version carry?", never "is this
  Solo?".
- **A platform-only path.** Meters belong to an offer version, whoever the
  provider is.

## Constraints

- No SQL outside `lib/Registry/DAO/` (step classes count as DAO).
- Stripe is the source of truth for billing; Registry is the source of truth for
  what happened. Stripe accrues and invoices; Registry writes no accrual code.
- Stripe live tests run only in CI. No mocks; test stand-ins for Stripe use the
  accepted `local *Registry::Service::Stripe::*_async` pattern only.
- Pre-alpha: no backward-compatibility shims. Existing Solo holders move to the
  new version by migration, as v3 → v4 did.
- Stripe rejects meter events whose timestamp is more than 35 days old. Events
  older than that can never be reported; see Backfill.

## Approaches considered

| | What it is | Trade-off |
|---|---|---|
| A. Record only | `metering_events` and the cap; nothing in Stripe | Cheapest now. Charging later is a code project: Customers, meters, subscriptions, forwarding. |
| **B. Full path at $0 (chosen)** | Record, plus Customer, meter, $0 metered price and $0 subscription per tenant; forward every use | Charging later is data. Costs about one step-8 PR more, and an agreement test with Stripe. |
| C. Record and meters, no Customers or subscriptions | Halfway | Leaves the hardest part for later; no event can be forwarded without a Customer. |

perigrin picked B: "we just don't charge *yet*".

## The model

### Metering and capacity (perigrin, 2026-12-05)

Two ways a resource runs out, and two mechanisms:

| | Metering | Capacity (built, step 8) |
|---|---|---|
| For | used-up things: an email sent, a run, a signup | reusable things: a seat, a place |
| Records | every use; a use is never undone | units held or committed now; a drop or refund returns them |
| Limit | an allowance or limit over a period | the resource's `capacity` |
| When full | refuse, or a waitlist | waitlist |

Seats stay on capacity. The email allowance and the daily signup limit are
metering. Both run out and both can use the same waitlist.

Attendance (`entitlement_uses`) is a use too: a ten-class pass is really a
metered allowance on an entitlement. It is left as it is in step 9, because it
works and nothing needs it moved; it is the likeliest thing to fold in later.

### What is metered

| Meter key | One event per | Resource it is recorded against | Labels kept with the event |
|---|---|---|---|
| `email_sends` | email actually handed to the transport (after `sendmail` succeeds) | `email sending` | notification type, `bulk` true/false |
| `workflow_runs` | workflow run created | the author's `run:<slug>`, whoever wrote the workflow, recorded against the entitlement `can_run` matched, in the author's schema; a system-started run with no right is recorded unattributed (`no_entitlement`) | `workflow` (slug), `provenance` (the author) and `started_by`: `staff`, `parent`, `anonymous`, `operator` or `system` |
| `tenant_signups` | studio provisioned (`Tenant->provision`, from `TenantPayment`) | `new studio signup`, a new platform resource | none; the visitor's IP stays where it is today (`tenants.created_from_ip`) |
| later: `connector_tool_calls` | MCP tool call | added by the connector plan | tool name |

Every email counts, including sign-in links and confirmations; only
announcements and updates (`message_announcement`, `message_update`, today's
`%CAPPED_TYPES`) are `bulk` and count toward the allowance.

### Where uses are recorded

- **Email:** `Registry::DAO::Notification->send_email`, directly after
  `sendmail` succeeds and in the same statement block that stamps `sent_at`.
  This is the one place an email leaves Registry.
- **Workflow runs:** `Registry::DAO::WorkflowRun->create`, the one place a run
  row is made.
- **Signups:** `TenantPayment->_provision_tenant`, in the transaction that
  inserts the tenant, under the lock it already takes.

Both write through one DAO, `Registry::DAO::MeteringEvent->record($db, ...)`.

### Whose entitlement

A use is recorded against the in-effect entitlement whose version grants the
resource (directly or through `offer_version_resources`) and whose holder is the
tenant the use happened in. The schema the use happened in names the tenant;
`registry` is the platform tenant.

- A studio's emails and runs → the studio's Solo entitlement.
- The platform's own emails and runs (signup, magic links on `registry`) →
  registry's own `Platform email sending` / `Platform run …` entitlements
  (`holder_is_offerer`). Recorded; never forwarded, because those versions carry
  no meters and the platform is not its own Stripe customer.

If no entitlement grants the resource, the use is still recorded, with a null
entitlement and the reason `no_entitlement`. A missing grant must never lose a
use or stop an email that already went out. (Runs are already refused earlier
by `can_run`, except system-started runs, which always proceed and so can land
here; this mostly guards email.)

Every run counts, including runs a parent or a visitor starts on a studio's
storefront (`session-checkout`, signup). They are the studio's use when metered
against its instance right; a run metered against a person's own right is that
person's use, and the studio's right is not spent. The
`started_by` label means a later price can be narrowed to staff runs by
publishing a version whose meter filters on it, without code (my call).

### Storage

`registry.metering_events` (the provider's ledger; every provider's events live
with its other sales records, and for step 9 the provider is always `registry`):

- `id` (uuid; also the Stripe meter event `identifier`)
- `entitlement_id` (nullable), `holder_tenant_id`, `resource_id`
- `meter_key`, `quantity` (integer, 1 for everything in step 9), `labels` jsonb
- `occurred_at`
- `source_kind` + `source_id`, unique together (`notification`/id, `workflow_run`/id): a retried send or a replayed insert cannot record twice
- `stripe_reported_at`, `stripe_report_error`, `stripe_first_attempt_at`, `backfilled` boolean
- for `email sends`, the label `counts_toward_allowance`: true only for a bulk email sent while the holder had no verified domain. Fixed when recorded, so a domain that later lapses does not retroactively spend allowance (my call).

Writing cross-schema from a tenant schema's transaction into `registry` is what
`holds_unbounded_by_slug` already reads across; the write is in the caller's
transaction.

### Meters on an offer version

New table `registry.offer_version_meters` (immutable with its version, by the
same trigger pattern as the version's other children):

- `offer_version_id`, `meter_key`, unique together. **One row per meter, not
  per resource**: Solo grants dozens of `run:*` resources, and a price per
  resource on one Stripe meter would bill each run once per item. Which uses
  feed a meter is fixed by where they are recorded, not by the row (my call,
  from the builder check).
- `labels` jsonb, default `{}`: an optional filter (for example
  `{"started_by": "staff"}`) a later version can use to price only some uses.
  Events that don't match are recorded but not forwarded for that version.
- `unit_price_cents` (≥ 0; 0 in step 9), `currency`
- `stripe_meter_id`, `stripe_price_id` (filled when the version is published to Stripe)

Meters are not payment plans. Payment plans are alternatives a customer chooses
between; meters are additive to whichever plan was chosen (Solo's 2.5% stays).

### Limits on metered use

A limit says how much of a metered use may happen. It has the same parts
wherever it lives:

- what it limits: a meter key, optionally narrowed by labels (`bulk: true`);
- whom it counts: **each holder** separately, or **everyone** together;
- over what period: **none** (all time) or a **day** in a named time zone;
- how many units;
- what lifts it: conditions such as `holder_has_verified_domain`;
- what happens when it is full: **refuse** with a message, or a **waitlist**.

Where it lives follows whom it counts:

- **Each holder** → an *allowance* on the offer version, because it is part of
  what the holder bought (the email allowance, below). A new number is a new
  version.
- **Everyone** → a *limit* on the resource, because it is the provider's
  supply, like capacity (the signup limit, below). `resources.limits` jsonb.

`MeteringEvent->remaining(...)` reads either, live, and is the one place a
limit is judged.

### The email allowance

A version may limit a metered use:
`policies.allowances = [{ resource: 'email sending', labels: { bulk: true }, units: 200, lifted_by: [{ kind: 'holder_has_verified_domain' }] }]`.

- No period: 200 in total, ever, **per holder**, not per entitlement row. The
  count is over the holder's events for that resource with
  `counts_toward_allowance`, whatever entitlement (or none) they were recorded
  against, so moving holders to a new version, or publishing v6, does not reset
  it (my call, from the builder check).
- **Per entitlement (perigrin, 2026-12-12).** An allowance may say
  `per: 'entitlement'`: it then counts only the uses recorded against that
  entitlement, so each run pack a holder buys is its own allowance and a
  second pack of the same version starts full. `can_run` already tries the
  holder's next unspent right. Absent, `per` is `'holder'`, the rule above;
  the email allowance keeps it. Only a `run:` resource may be per
  entitlement: a run is charged to the right `can_run` chose, while mail
  and the connector charge the holder's first right, so a second pack of
  mail would never be spent. Queued bulk mail counts only toward a
  per-holder allowance.
- `holder_has_verified_domain` reads `registry.tenant_domains.status = 'verified'`
  for the holder. It joins the condition vocabulary the step-8 conditions use.
- Changing the number or the waiver is a new version, never a setting.
  `platform_settings.unverified_tenant_daily_mail_cap` is deleted.

`Registry::DAO::MeteringEvent->remaining($db, $entitlement, $resource, \%labels)
-> $n | undef` (undef: no limit or lifted) reads the version's allowance live:
count of matching events, plus bulk notifications queued and not yet sent or
abandoned (a row `SendNotifications` stopped retrying after three days does not
hold allowance), plus the recipients of scheduled bulk messages not yet sent.
Because the count is live, cancelling a scheduled message releases its share
(my calls).

### The email limit, as the studio meets it

- **At compose** (`Message->send_message`, used by `Controller::Messages` and
  `Controller::AdminDashboard`): one bulk message to N recipients needs N. Under
  a per-tenant advisory lock, if `remaining < N` the whole message is refused
  and nothing is queued: "This message goes to 50 families and you have 10 bulk
  emails left. Verify your domain to send without a limit." with a link to
  `/admin/domains`.
- **At send** (`SendNotifications`): the hold logic stays only as a backstop;
  with compose reserving, it should never fire. If it does, it logs a warning.
- **Dashboard:** an unverified studio's admin dashboard shows "143 of 200 bulk
  emails used. Verify your domain to remove the limit."
- **Platform:** the operator's cross-tenant view gains usage per tenant per meter.

### Stripe

- **Publishing a version's meters:** for each `offer_version_meters` row, find
  or create the Stripe Billing Meter for `meter_key` on the platform account
  (`event_name` = meter key, sum aggregation, customer mapping by
  `stripe_customer_id`), then create a metered Price for it at
  `unit_price_cents`. Stored on the row. Done by the migration that publishes
  the new Solo version, through the same Service::Stripe as everything else.
- **Customer:** `registry.tenants.stripe_customer_id`. Created when a tenant
  accepts a version with meters (in the acceptance step, after the entitlement
  commits, by a job, idempotency key from the tenant id). Existing Solo holders
  get theirs from a one-off job the migration enqueues.
- **Subscription:** one per entitlement with meters, one item per meter price,
  no payment method required. Stored as `entitlements.stripe_subscription_id`.
  Ending the entitlement cancels it.
- **Forwarding:** a recurring Minion job (`report_meter_events`, every 5
  minutes, registered and asserted by the existing task-name test) takes
  unreported events whose entitlement's version has the meter and whose holder
  has a Customer, oldest first, and posts each to `/v1/billing/meter_events`
  with `identifier` = event id, `timestamp` = `occurred_at`, payload
  `stripe_customer_id` and `value` = quantity. Success stamps
  `stripe_reported_at`; a clear refusal (4xx) stamps the error and retries next
  run. Stripe deduplicates `identifier` only for about a day, so an ambiguous
  failure (timeout, 5xx) is retried only while `stripe_first_attempt_at` is
  under 20 hours old; after that the event is left for operator review instead
  of risking a second count (my call). An event
  approaching 30 days unreported raises an operator alert, before Stripe's
  35-day window closes.
- **Known gap (schema isolation):** a run is recorded in the author's schema
  (`<author>.metering_events`), and `due_for_stripe` reads only
  `registry.metering_events`. A priced event recorded in a tenant author's
  schema is therefore not forwarded to Stripe yet. Nothing is lost today: every
  run right is $0 (the default internal offer, and Solo v5's `workflow_runs`
  meter is $0). The gap is only for tenant authors: `registry`'s own events are
  recorded in `registry.metering_events` and would be forwarded. Forwarding
  author-schema events has to be built before any tenant prices a run.
- **Agreement:** a CI-only stripe-live test records events for a test tenant,
  runs the job, and compares Stripe's meter event summaries with our totals.

### Scheduled messages

`Message->send_message` queues nothing for a message with `scheduled_for`; the
notifications are made later by `send_scheduled_message`. The compose check
still counts its recipients (see `remaining`), so the studio is told at
compose, and `send_scheduled_message` checks again under the same lock as the
backstop.

### Backfill

The migration records history from what exists: sent emails from
`notifications` (every tenant schema, `sent_at IS NOT NULL`) and runs from
`workflow_runs`. Backfilled rows are `backfilled = true` and are never sent to
Stripe (most are past 35 days, and none were priced). Solo v1–v4 never granted
`email sending`, so backfilled emails carry a null entitlement with reason
`no_entitlement`. Bulk ones sent while the tenant had no verified domain count
toward the allowance, so a tenant that already sent 150 announcements has 50
left.

### Moving existing holders (perigrin's ruling)

New tenants "need to be blocked from spam but be allowed to kick the tires".
The 200 lifetime bulk allowance is that line: enough to try Registry with real
families, not enough to run a list from an unverified domain. Existing Solo
holders move to v5 anyway: the migration relaxes the "only onto terms they
already agreed to" guard for this one move, records a new `terms_version` on
each moved entitlement, and says in its header why that is safe now (production
holds no studio tenants). It still refuses holders whose entitlements link a
payment.

### Signups: 10 a day, then a waitlist (perigrin)

New studios "need to be blocked from spam but be allowed to kick the tires".

- **Per address:** one studio per IP address per rolling 24 hours. Already
  shipped separately (PR #524, `platform_settings.signups_per_ip_per_day`).
- **Overall:** the platform resource `new studio signup` carries the limit
  `{ meter: tenant_signups, counts: everyone, period: day in America/New_York, units: 10, when_full: waitlist }`
  (the zone is my call: the platform has no zone of its own, and the studio we
  serve is in New York). The operator's usage view lets Alex change the 10.
- **Waitlist first, oldest first (perigrin).** When a day opens, its places go
  to people waiting before anyone arriving that day:
  - the existing waitlist sweep (every five minutes) offers the open places to
    the oldest waiting entries, by email with a link that holds a place for 48
    hours (my call, matching step 8's camp hold);
  - a held place counts as taken for the day it was offered;
  - a lapsed or declined offer goes to the next person waiting, and only when
    nobody is waiting does a place go to whoever arrives;
  - the link resumes the signup with its place held; finishing it records the
    signup against that place, not a new one.
- **What a visitor sees** when today's places are taken and offered: the
  signup's first page becomes a waitlist form (name, email, studio name) and a
  line: "We're welcoming a limited number of new studios each day. Leave your
  details and we'll email you when a place opens. You'll have 48 hours to use
  it." The check is on the first page, so nobody fills in the signup only to be
  refused. That needs a step class for the first step of `tenant-signup`
  (today a plain `WorkflowStep`), and the review step checks again under the
  lock.
- **The waitlist grows a second kind of holder.** `waitlist_entries` requires a
  child and a paying parent. A signup entry is held by a person known only by
  name and email, with the studio name kept with the entry; no account exists
  until they sign up. The entry's `resource_id` is `new studio signup`. The
  existing offer, hold, lapse and email machinery is reused; the emails get
  signup wording.
- The per-address limit still applies to a waitlisted person's signup.

## Rules that hold

- A use and its event commit together or not at all.
- Recording never blocks on Stripe; Stripe never blocks a use.
- Code reads a version's meters and allowances; it never names an offer.
- Each event reaches Stripe at most once (`identifier`) and at least once (retry
  until reported or alarmed).
- The allowance is read live at the moment of the request, never cached.

## Order of work (proposed)

1. `metering_events`, `MeteringEvent->record`, the three recording points, backfill.
2. `offer_version_meters`, allowances, `holder_has_verified_domain`; Solo v5
   with `email_sends` and `workflow_runs` at $0 and the 200 bulk allowance;
   holders moved; the settings row deleted.
3. Compose-time refusal, dashboard line, operator usage view.
3a. The signup limit: `resources.limits`, the first-step check, the waitlist's
    second kind of holder, the sweep's daily offers and their emails.
4. Stripe: meters and prices at publish, Customers, subscriptions, the
   forwarding job, the 30-day alarm.
5. The stripe-live agreement test and an end-to-end acceptance test.

## Left to the builder

- Exact JSON validation (CHECK constraints) for `allowances`.
- The Stripe meter's `customer_mapping` and `value_settings` field names, read
  from Stripe's docs at the pinned API version, and whether a $0 subscription
  needs `payment_behavior` set to be created without a card (spike it in test
  mode first).
- Index choices on `metering_events`.
- Wording and design-system markup of the dashboard line and refusal.
