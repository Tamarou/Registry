# SACP Stripe Connect Onboarding

Operator runbook for wiring SACP's Stripe Standard connected account into
Registry so SACP can take paid enrollments.

Registry makes **direct charges**: every sale is charged on the selling
tenant's own Stripe account, with a `Stripe-Account` header naming it, and the
platform's share is the charge's `application_fee_amount`. There is no
`transfer_data`, no `on_behalf_of` and no `reverse_transfer`. The customer,
payment method, refunds and disputes all live on SACP's account. See
[ADR 003](../decisions/003-direct-charges-stripe-source-of-truth.md) for the
decision.

This runbook covers one tenant. Repeat it for any future tenant that needs
paid enrollment. The platform tenant (`registry`) is set up by
[the platform tenant bootstrap runbook](platform-tenant-bootstrap.md), not by
this one.

Placeholders:

| Placeholder | Means |
|---|---|
| `acct_PLATFORM` | Tamarou's own (platform) Stripe account id |
| `acct_XXXX` | SACP's connected account id |
| `<sacp-slug>` | SACP's `registry.tenants.slug` |
| `<platform-host>` | the host Registry is served on |
| `sk_test_...`, `whsec_...` | a Stripe secret key and a webhook signing secret |

Never paste a real key or signing secret into a ticket or this file.

---

## 1. Create / locate SACP's Standard connected account

The normal path is self-service: an admin of SACP opens **Payments**
(`/offer-publishing`; the old `/admin/billing` redirects there) and presses
connect. `POST /admin/billing/connect` creates a Standard account on Stripe,
writes its id to `registry.tenants.stripe_connect_account_id` before
redirecting, and sends the admin to Stripe's hosted onboarding. When Stripe
sends them back to `/admin/billing/return`, Registry reads the account, writes
`stripe_charges_enabled` and `stripe_details_submitted`, and returns the admin
to `/offer-publishing`, which shows the account's status. If Stripe cannot be
reached there, nothing is written and Payments says so beside the status as
last recorded.

If the account has to be found or finished by hand instead:

1. Log in to the platform Stripe account (`acct_PLATFORM`).
2. Go to **Connect → Accounts** and open SACP's Standard account (or create
   one).
3. Complete onboarding.

   **Check:** the account overview shows `charges_enabled: true` and
   `details_submitted: true`. If it shows "Restricted" or either flag is false,
   SACP must finish Stripe's identity and bank-account steps first.

---

## 2. Record the connected account and check SACP's platform terms

1. Find SACP's slug:

   ```sql
   SELECT slug, name, stripe_connect_account_id,
          stripe_charges_enabled, stripe_details_submitted
     FROM registry.tenants WHERE name ILIKE '%sacp%';
   ```

   **Check:** one row. If `stripe_connect_account_id` is already `acct_XXXX`
   and both flags are true, the self-service flow did this step; go to step 3.

2. Only if the row does not name the account yet, record it:

   ```sql
   UPDATE registry.tenants
      SET stripe_connect_account_id = 'acct_XXXX',
          stripe_charges_enabled    = true,
          stripe_details_submitted  = true
    WHERE slug = '<sacp-slug>';
   ```

   **Check:** `UPDATE 1`. Re-run the step 1 query and see `acct_XXXX` with both
   flags true.

   After this the flags are kept current by `account.updated` on the Connect
   endpoint (section 3), which updates only the tenant whose
   `stripe_connect_account_id` is the account the event is for. Hand edits are
   needed only before that endpoint exists.

3. Confirm SACP holds a platform entitlement to payment processing. A payment
   is created only for a tenant with one in effect; there is no fallback to
   Free or 0 (section 6, "Revenue share rate"):

   ```sql
   SELECT o.name, p.kind, p.fraction, e.state
     FROM registry.entitlements e
     JOIN registry.tenants t ON t.id = e.holder_tenant_id
     JOIN registry.offer_versions v ON v.id = e.offer_version_id
     JOIN registry.offers o ON o.id = v.offer_id
     JOIN registry.resources r ON r.id = v.resource_id
     JOIN registry.offer_version_payment_plans p
       ON p.offer_version_id = v.id AND p.id = e.payment_plan_id
    WHERE r.name = 'payment processing'
      AND t.slug = '<sacp-slug>';
   ```

   **Check:** one `active` row, `Solo`, `0.025`. Solo v1 is described in
   [section 9 of the bootstrap runbook](platform-tenant-bootstrap.md#9-solo-v1-and-the-platforms-0-offer-to-itself).

Changing `stripe_connect_account_id` later does not move existing payments.
Each payment copies the account into `metadata.stripe_account_id` when it is
created, and every intent, retrieve, cancel and refund for that payment goes to
that account.

---

## 3. Webhook configuration

Registry has **two** Stripe webhook endpoints, each with its own signing
secret. A delivery signed for one never verifies at the other.

| Endpoint | Stripe setting | Secret variable | Receives |
|---|---|---|---|
| `POST /webhooks/stripe` | **Events on your account**, on `acct_PLATFORM` | `STRIPE_WEBHOOK_SECRET` | events on the platform's own account: tenant billing, `application_fee.refunded`, and the platform tenant's own sales |
| `POST /webhooks/stripe/connect` | **Events on Connected accounts**, on `acct_PLATFORM` | `STRIPE_CONNECT_WEBHOOK_SECRET` | events on sellers' accounts, SACP's included |

Both secrets are in the `registry-stripe` env group (`render.yaml`), shared by
the web service and the worker. With `MOJO_MODE=production`, startup logs
`STRIPE_CONNECT_WEBHOOK_SECRET is not set in production: ...` at error when it
is missing, and the Connect endpoint then answers every delivery with 500
`Webhook verification not configured`.

### 3.1 The platform endpoint

1. In the Stripe dashboard on `acct_PLATFORM`, go to **Developers → Webhooks**
   and open (or add) the endpoint `https://<platform-host>/webhooks/stripe`,
   listening to **Events on your account**.
2. Select these events:
   - `customer.subscription.updated`, `customer.subscription.deleted`,
     `customer.subscription.trial_will_end`, `invoice.payment_succeeded`,
     `invoice.payment_failed` (tenant billing)
   - `application_fee.refunded` (the platform's fee on a seller's charge was
     returned; see section 6)
   - `payment_intent.succeeded` (the platform tenant's own sales, which are
     made on `acct_PLATFORM` and settle in the `registry` schema)
3. Copy the endpoint's signing secret into `STRIPE_WEBHOOK_SECRET`.

   **Check:** in the endpoint's delivery log, recent deliveries answer 200. A
   400 `Invalid signature` means the secret in `STRIPE_WEBHOOK_SECRET` is not
   this endpoint's.

### 3.2 The Connect endpoint

1. On `acct_PLATFORM`, **Developers → Webhooks → Add endpoint**:
   - URL `https://<platform-host>/webhooks/stripe/connect`
   - Listen to **Events on Connected accounts**
   - API version `2024-12-18.acacia`. The handler reads an invoice's
     subscription from the top-level `invoice.subscription`, which is where
     that version puts it.
2. Select these events:
   - `payment_intent.succeeded`
   - `invoice.paid`, `invoice.payment_failed`, `invoice.voided`,
     `invoice.marked_uncollectible`
   - `account.updated`
   - `refund.updated`
   - `subscription_schedule.canceled`, `customer.subscription.deleted` (a
     schedule Stripe cancelled on its own; see section 6)
   - the refund, dispute and customer events Registry stores (`STRIPE_MOVES`
     in `Webhooks.pm`): `charge.refunded`, `charge.refund.updated`,
     `refund.*`, `charge.dispute.*`, `customer.*`
3. Copy this endpoint's signing secret into `STRIPE_CONNECT_WEBHOOK_SECRET`
   and redeploy.

   **Check:** the startup log has no
   `STRIPE_CONNECT_WEBHOOK_SECRET is not set in production` line, and the
   endpoint's delivery log shows 200s, not 500 or 400.

### 3.3 What the Connect endpoint does with an event

**The tenant is found by `event.account`**, the top-level account Stripe puts
on every Connect event, matched exactly against
`registry.tenants.stripe_connect_account_id`. Metadata is never used to pick
the tenant: the seller can edit metadata on its own account. If a
`payment_intent.succeeded` names a different `tenant_slug` in metadata, the
account wins and a warning is logged.

| Event | What happens |
|---|---|
| any event for an account no tenant names | 200 `OK (no tenant)`, logged, not claimed; except the refund, dispute and customer events below, which are stored with no tenant |
| `payment_intent.succeeded` for the intent Registry stored on the payment | settles the payment in SACP's schema: completes it, records the fee, finalizes the enrollments |
| `payment_intent.succeeded` for a payment Registry did not make (no or non-UUID `metadata.payment_id`, no such payment, or not the intent Registry stored), such as SACP's own Terminal or counter sale | 200, logged, ignored |
| `payment_intent.succeeded` for an intent Registry created and later replaced (listed in the payment's `metadata.superseded_intent_ids`) | nothing settles, staff are alerted, and the `superseded_refund` job refunds it in full (section 6) |
| `invoice.paid`, `invoice.payment_failed`, `invoice.voided`, `invoice.marked_uncollectible` | the subscription is read from SACP's account with `expand[]=schedule`; only an invoice whose schedule Registry recorded, with `billing_reason` `subscription_create`, `subscription_cycle` or `subscription_update`, marks an instalment row |
| `subscription_schedule.canceled`, `customer.subscription.deleted` for a schedule Registry made | when its place is still active and instalments are left unbilled, alerts the admins once per schedule and changes nothing (section 6); not one Registry cancelled itself |
| `account.updated` | mirrors `charges_enabled` and `details_submitted` onto the tenant row, when the account in the event is the one it was delivered for |
| `refund.updated` for a refund Registry holds as pending | settles that refund (section 6, "Refunds"); once it has succeeded it is also stored and applied to the bookings, as below |
| a refund (`refund.*`, `charge.refund.updated`, or `charge.refunded` when it lists its refunds) of a payment Registry made for SACP | **stored, then applied**: the row in `registry.webhook_events` keeps the account, tenant and payload, and an `entitlement-stripe-move` run applies it in the background, setting `processed_at`. A succeeded full refund ends the bookings that payment bought and frees their seats; a partial one is recorded against them and leaves them in effect; pending, failed and canceled refunds change nothing. The offer's refund policy does not gate this: Stripe has already moved the money. If the run fails three times, SACP's admins are alerted. |
| other refund, dispute and customer events (`charge.dispute.*`, `customer.*` except `customer.subscription.deleted`, and refunds of payments Registry did not make) | **stored, not applied**: the row keeps the account, tenant and payload, with `processed_at` NULL. Nothing in Registry changes. |
| anything else | claimed, logged as not handled, 200 |

To see what has been stored unapplied:

```sql
SELECT stripe_event_id, event_type, account, tenant_id, received_at
  FROM registry.webhook_events
 WHERE processed_at IS NULL
 ORDER BY received_at DESC;
```

A refund SACP makes in its own Stripe dashboard is applied to the bookings its
payment bought (above). A dispute is still only stored here: act on it by hand
until Registry applies those events.

### 3.4 Instalment invoices Stripe collected but Registry did not record

An instalment invoice billed before its schedule was recorded is retried for a
day and then dropped. The `instalment_reconcile` job closes that gap: for every
tenant with a Stripe account, it lists the paid invoices of each schedule that
still has a `pending` or `failed` row, on that tenant's account, and settles
them as `invoice.paid` would.

`instalment_reconcile` is queued when the web server starts, if none is
already waiting, to run an hour later. It does not queue itself again.

1. Run it now on the worker or web host:

   ```bash
   ./registry minion job -e instalment_reconcile
   ```

2. **Check:** the instalment rows now show `completed` with
   `metadata.stripe_invoice_id` set:

   ```sql
   SELECT id, instalment_seq, status, metadata->>'stripe_invoice_id' AS invoice
     FROM "<sacp-slug>".payments
    WHERE stripe_schedule_id = '<sub_sched_...>'
    ORDER BY instalment_seq;
   ```

3. Read the log for `instalment_reconcile: ... matches no owed row`. That line
   means Stripe collected an invoice that no payment row records. Settle it
   with SACP by hand.

### 3.5 The platform's own account

The platform tenant sells like any seller: its row names `acct_PLATFORM` and
its payments carry `Stripe-Account: acct_PLATFORM`. Stripe accepts a
`Stripe-Account` header naming the API key's own account: the
`RESULT:` line of `t/stripe-live/platform-account-header.t` records it accepted
on 2026-11-23 (API `2024-12-18.acacia`, test mode) for creating and confirming
a payment intent, creating a customer and retrieving the intent, and records a
header naming a nonexistent account refused. So the payment step sends the
header for every seller, the platform included, and has no special case. If
Stripe ever refuses it, that live test fails.

The platform's own sales take no fee because `registry` holds a 0% entitlement,
and a zero fee is omitted. Setting that up is covered by
[the bootstrap runbook](platform-tenant-bootstrap.md), not here.

---

## 4. Deploy checklist

Perform these steps in order. Do not skip the row-count check — the
`tenant-scoped-payments` migration moves rows out of `registry.payments` into
per-tenant payment tables and will abort loudly on a pre-flight condition:

| Pre-flight | Error trigger | Remediation |
|---|---|---|
| Payer-residency | A registry-resident tenant payment's payer does not exist in the tenant schema | `SELECT copy_user(dest_schema => '<slug>', user_id => '<id>');` for each missing user |

**Expected prod state before deploy:** approximately zero tenant-tagged payment
rows in `registry.payments` (pre-alpha). Confirm actual counts with perigrin by
querying the production DB against the spec risk table before deploying.

```sql
-- Query before deploy -- should return 0 or a small number to review
SELECT metadata->>'tenant_slug' AS tenant, COUNT(*)
FROM registry.payments
WHERE metadata->>'tenant_slug' IS NOT NULL
GROUP BY 1;
```

**`STRIPE_SECRET_KEY` must be set.** It is required to take any priced
payment: without it, or when the selling tenant's Stripe account is not ready
(`stripe_connect_ready`), a priced cart is refused with a message to the user
and nothing is enrolled. Only a $0 cart completes without Stripe.

**Deploy steps:**

```bash
# Apply both new sqitch changes
carton exec sqitch deploy

# Confirm changes applied
carton exec sqitch status
```

The deploy applies `tenant-stripe-connect` (adds Connect columns to
`registry.tenants`) and then `tenant-scoped-payments` (backfills payment tables
into every existing tenant schema, repoints `enrollments.payment_id` FKs
tenant-locally, and moves any registry-resident tenant payment rows).

**Post-deploy smoke check** (`<hostname>` is the tenant's domain;
`$DATABASE_URL` must already be exported in the shell):

```bash
# Health endpoint must return green
curl https://<hostname>/health

# Optional: confirm tenant schema has payment tables
psql $DATABASE_URL -c "\dt <sacp-slug>.pay*"
```

Then run one test-mode paid enrollment on a test tenant (see step 5).

---

## 5. Live validation (test mode before going live)

Use Stripe **test** keys and a Stripe test connected account. Do not use live
keys: `Registry::Service::Stripe->from_env` refuses an `sk_live_` key unless
`MOJO_MODE=production`. Configure both endpoints of section 3 in test mode and
set:

```bash
export STRIPE_SECRET_KEY=sk_test_...                # test secret key
export STRIPE_WEBHOOK_SECRET=whsec_...              # test platform endpoint's secret
export STRIPE_CONNECT_WEBHOOK_SECRET=whsec_...      # test Connect endpoint's secret
```

1. Point a test tenant at a test connected account (sections 1 and 2, with
   `<test-slug>` and the test account `acct_XXXX`).

   **Check:** section 2 step 3's query returns one active entitlement.

2. Complete one paid enrollment for that tenant with test card
   `4242 4242 4242 4242`, and note the amount in cents.

   **Check:**

   ```sql
   SELECT id, status, amount_cents, platform_fee_cents,
          platform_offer_version_id, platform_payment_plan_id,
          stripe_payment_intent_id, metadata->>'stripe_account_id' AS account
     FROM "<test-slug>".payments ORDER BY created_at DESC LIMIT 1;
   ```

   `status = 'completed'`, `account = 'acct_XXXX'`, both platform ids set.
   `platform_fee_cents` is the amount times 0.025 (Solo v1), in whole cents,
   rounded half to even; for a zero fee it is 0. The enrollment is in
   `"<test-slug>".enrollments`, and `registry.payments` has no row with this
   id.

3. Read the intent **on the connected account**:

   ```bash
   curl -s https://api.stripe.com/v1/payment_intents/<pi_...> \
     -u "$STRIPE_SECRET_KEY:" -H "Stripe-Account: acct_XXXX"
   ```

   **Check:** `status` is `succeeded`, `application_fee_amount` equals
   `platform_fee_cents` (the field is absent when the fee is 0), and there is
   no `transfer_data` and no `on_behalf_of`. For an instalment payment,
   `customer` is set, and that customer is on `acct_XXXX` too. The same request
   **without** `Stripe-Account` fails with `No such payment_intent`: the charge
   is not on the platform account.

4. Read the fee **on the platform account** (no `Stripe-Account`):

   ```bash
   curl -s https://api.stripe.com/v1/application_fees \
     -u "$STRIPE_SECRET_KEY:" -G -d charge=<ch_... from latest_charge>
   ```

   **Check:** one fee whose `amount` equals `platform_fee_cents` and whose
   `account` is `acct_XXXX`.

5. Confirm the event arrived at the Connect endpoint:

   ```sql
   SELECT event_type, processed_at
     FROM registry.webhook_events
    WHERE event_type = 'payment_intent.succeeded'
    ORDER BY received_at DESC LIMIT 1;
   ```

   **Check:** `processed_at` is set, and the Connect endpoint's (not the
   platform endpoint's) delivery log in Stripe shows the event answered 200.

6. Run the live suite (section 7).

   **Check:** it passes. Its refund tests make a full and a partial refund on
   the tenant account and assert the refund is found with `Stripe-Account` and
   the fee's `amount_refunded` stays 0. `in-studio-booking-payment.t` books
   seats through `in-studio-booking` and asserts the PaymentIntent is on the
   studio's account with `application_fee_amount` 2.5% of the amount, no
   `transfer_data`, and one PaymentIntent however often the payment step is
   retried.

Once all six checks pass, SACP can be switched from test to live keys.

---

## 6. Platform rate and refund behavior

### Revenue share rate

The tenant's platform entitlement is the source of its rate. Each tenant holds
an entitlement in `registry.entitlements` to an offer version for the resource
"payment processing", with one of that version's payment plans. Signup grants
it. The rate is the `fraction` on that payment plan
(`registry.offer_version_payment_plans`). Solo v1 carries `0.025` (2.5%).

`Registry::PriceOps::PlatformTerms::platform_terms_for_tenant($db,
$tenant_slug)` resolves the entitlement in effect now. It returns the offer
version id, the payment plan id and the rate as an exact decimal string
(`"0.025"`, never a float). There is no fallback to Free or to 0.

For a tenant whose row sets `stripe_connect_account_id`,
`Registry::DAO::Payment->create` resolves those terms when the payment is
created and keeps the rate, offer version id and payment plan id in the
payment's metadata, so every retry sends the same `application_fee_amount`
(integer cents, rounded half to even). Such a tenant with no entitlement in
effect is refused by name, and no payment row is written. A tenant with no
`stripe_connect_account_id` is not resolved at create: its row is written with
no rate, and its terms are read from the tenant's entitlement in effect only
when a fee is recorded. When the fee is recorded, the payment row is stamped
with the terms it was charged under: `platform_offer_version_id` and
`platform_payment_plan_id`.

### Refund policy

An ordinary refund keeps the platform's fee whatever the refund policy says:
it sends no `refund_application_fee` (section 6, "Refunds").

Only returning the platform's fee reads the refund policy, and it reads the
policy of the offer version stamped on the payment, not the tenant's current
entitlement. The policy is `policies->'refund'` on `registry.offer_versions`,
read through `Registry::DAO::Payment::stamped_platform_terms`.

- The platform's fee can be returned only when the stamped version's refund
  policy is `keep_fee_with_admin_exception` (Solo v1's).
  `Registry::DAO::Payment::refund_platform_fee_async` does this. It refuses,
  before calling Stripe, any payment with no stamp or under any other policy.

Solo keeps the fee on a refund by default. When the fault was the platform's,
an admin of the platform tenant applies the exception with the
`platform-fee-refund-exception` workflow (`/platform-fee-refund-exception` on
the platform's host):

- **Who may:** a member of `registry` with the `admin` role, acting as
  `registry`. Every step also asks for the operator right, so an admin of any
  other tenant, `registry` staff, and a platform admin acting as another
  tenant are all refused.
- **Find the payment:** the tenant's slug and the payment id. Refused unless
  the tenant exists, the payment is that tenant's, it has been refunded, its
  stamped platform offer version's refund policy is
  `keep_fee_with_admin_exception`, and some of its fee is not yet returned.
- **Record the reason:** written once on the payment, under
  `metadata.platform_fee_refund_exception`: the reason, the amount (the whole
  fee not yet returned), the stamped version, the admin and the time, with the
  idempotency key `platform-fee-refund:<payment id>`. Applying it again keeps
  the first record.
- **Return the fee:** `refund_platform_fee_async` reads the fee id from the
  seller's charge, then reads the fee on the platform account and refuses
  (before sending anything) a fee whose `charge` is not the payment's charge
  or whose `account` is not the payment's `metadata.stripe_account_id`, and a
  recorded amount larger than the whole fee. It then calls
  `POST /v1/application_fees/{fee}/refunds` on the platform account (no
  `Stripe-Account`) under the recorded key, for the recorded amount or, when
  some of the fee was returned outside the workflow after the request was
  recorded, for only what is left.
- **Pressing it again** is safe and finishes the run. If
  `platform_fee_refunded_cents` already shows the whole fee returned, nothing
  is read or sent. Otherwise, if Stripe's fee shows nothing left (`amount`
  equals `amount_refunded`: an earlier press, or a return by hand), nothing is
  sent and Stripe's `amount_refunded` is recorded on the payment. The
  complete screen says the fee was already returned.
- **The result:** the kept-fee figure (`payments.platform_fee_refunded_cents`)
  changes when Stripe sends `application_fee.refunded` to the platform
  endpoint, or when a press finds the fee already returned in full; a fee
  refund the workflow sends is not recorded until that event arrives.

### Refunds

Every refund Registry makes is a refund on the seller's account: the request
carries `Stripe-Account` naming the account in the payment's
`metadata.stripe_account_id`, and sends only `payment_intent`, `amount` and
`reason`, under an Idempotency-Key. It sends no `reverse_transfer` (there is
no transfer to reverse) and no `refund_application_fee`, so Tamarou keeps its
fee.

| Refund | Key | `reason` | `amount` |
|---|---|---|---|
| capacity increment (payment step or webhook) | `refund:capacity:<payment_id>:<seq>` | `requested_by_customer` | the increment's `cents` |
| approved drop | `refund:drop:<payment_id>:<enrollment_id>` | `requested_by_customer` | the enrollment's approved `refund_amount_cents` |
| paid superseded intent (`superseded_refund` job) | `refund:superseded:<pi_...>` | `duplicate` | not sent: the whole charge |

Stripe refuses a reused key whose parameters differ. A refund issued by hand
under one of these keys must send exactly the same parameters, with the same
`Stripe-Account`.

**Pending refunds are held.** A refund Stripe answers `pending` or
`requires_action` is not counted. Registry holds it in the payment's
`metadata.pending_refunds` (keyed by refund id, with its key, cents and
reason) and settles it when `refund.updated` for that refund reaches the
Connect endpoint: `succeeded` counts it, settles its capacity increment or
marks the dropped enrollment `refund_status = 'processed'`; `failed` or
`canceled` records it in `metadata.failed_refunds` and
`metadata.refund_last_failure`, and alerts staff that it is still owed. While a
refund is held, a retry under its key returns the held refund instead of
sending again.

**The kept fee is recorded from `application_fee.refunded`.** When any part
of the platform's fee on a seller's charge is returned, whoever returned it,
Stripe sends `application_fee.refunded` to the **platform** endpoint. Registry
finds the tenant by the fee's `account`, reads the charge on that account to
find its payment intent, and sets the payment's
`platform_fee_refunded_cents` to the fee's `amount_refunded`. The highest
amount seen wins, so a late or repeated event never lowers it. What the
platform kept is `platform_fee_cents - platform_fee_refunded_cents`:

```sql
SELECT id, platform_fee_cents, COALESCE(platform_fee_refunded_cents, 0) AS fee_returned
  FROM "<sacp-slug>".payments
 WHERE stripe_payment_intent_id = '<pi_...>';
```

### A paid superseded intent

When a parent pays an intent Registry had already replaced (an old browser
tab), the Connect endpoint settles nothing, alerts staff ("A replaced card
payment was charged and is being refunded"), and after commit queues the
`superseded_refund` job (10 attempts). It refunds the whole charge on the
account the payment names, as in the table above, and emails the parent. It is
one of the three refunds Registry starts on its own; the other two are the
in-studio money rules below. If Stripe refuses the request or
the last attempt fails, staff get "Refund failed: refund it by hand".

To refund it by hand:

1. Read the account from the payment:

   ```sql
   SELECT metadata->>'stripe_account_id' AS account
     FROM "<sacp-slug>".payments WHERE id = '<payment_id>';
   ```

2. List refunds for the intent on that account:

   ```bash
   curl -s https://api.stripe.com/v1/refunds \
     -u "$STRIPE_SECRET_KEY:" -H "Stripe-Account: acct_XXXX" \
     -G -d payment_intent=<pi_...>
   ```

   **Check:** if a `succeeded` or `pending` refund is listed, stop: it is
   refunded or on its way.

3. Only on an empty list, refund it with the job's own parameters:

   ```bash
   curl -s https://api.stripe.com/v1/refunds \
     -u "$STRIPE_SECRET_KEY:" -H "Stripe-Account: acct_XXXX" \
     -H "Idempotency-Key: refund:superseded:<pi_...>" \
     -H "Stripe-Version: 2024-12-18.acacia" \
     -d payment_intent=<pi_...> \
     -d reason=duplicate
   ```

   **Check:** the response's `status` is `succeeded` (or `pending`; list again
   later). Nothing in Registry records this refund: the payment row is not
   touched by the job either.

### In-studio booking money rules

perigrin's answers to the in-studio money questions (ADR 005, rulings 7a-7c),
as Registry applies them. Each system refund keeps the platform's fee, like
every refund (ADR 003).

- **Late payment after the hold lapsed (7a).** When a booking's payment
  succeeds after its seat hold lapsed, `CompleteBooking` takes the seats again
  under the occurrence's lock if they still fit, and books them. If they do
  not, or the class has already started or ended, nothing is booked: it records `booking_refund` on the run, emails the
  booker and alerts the studio's admins ("A paid booking could not be made: it
  is being refunded"), and refunds the whole charge through
  `Payment->refund_async` under `Idempotency-Key: refund:booking:<run id>`,
  despite a refund-none policy. A failed refund is recorded on the payment
  (`refund_last_failure`) and retried by the run's driver; its last attempt
  halts the run and alerts the admins. To refund it by hand, list refunds for
  the intent first, as in "A paid superseded intent".
- **Paid amount differs from the quote (7b).** A `payment_intent.succeeded`
  whose amount differs from an offer payment's `amount_cents` (the quote) books
  nothing. The Connect endpoint fails the payment, emails the payer, alerts the
  studio's admins and the platform's admins ("A payment for the wrong amount
  was refused and is being refunded"), and after commit queues
  `superseded_refund` with kind `wrong_amount`, which refunds the whole charge
  under `Idempotency-Key: refund:wrong_amount:<pi_...>`. Staff book by hand at
  the right price if the customer still wants the seats. A cart payment (no
  offer version) is unchanged: the event answers 500 and Stripe retries.
- **Fee rounding (7c).** The 2.5% fee is computed once, when the payment row
  is written, in integer cents, rounding an exact half to the even cent
  (`Registry::DAO::Payment::application_fee_cents`: 32.5 ¢ is 32 ¢, 37.5 ¢ is
  38 ¢). A fee that rounds to 0 is not sent at all, never as 0.

### Clearing a stranded refund debt

A **refund debt** is a refund Registry owes, on the seller's account, that it
has not yet issued, because the refund call itself failed after the settlement
transaction had already committed. The payment carries it as
`refund_owed_cents > 0` (or an unresolved `metadata.refund_manual_review`
flag), and its `status` is whatever the money says (`completed`,
`partially_refunded`). It is **not** `refund_pending`: a payment's status reads
`refund_pending` only while a refund of it is pending with Stripe
(`metadata.pending_refunds` holds it), which needs no one until Stripe answers.
Two different things put a debt on a row, and they leave DIFFERENT
enrollment state behind:

- **The seat was gone.** A capacity re-check at capture found the child's seat
  taken, put them on the session's waitlist, and recorded the debt. The seat is
  released, so this payment holds a `cancelled` enrollment row with
  `drop_reason = 'seat_unavailable_refunded'`, and the child has a `waiting`
  row in `waitlist` for that session.
- **The seat was already theirs.** The child already held a live seat from a
  DIFFERENT payment -- a free enrolment, an admin add, an earlier purchase --
  so this cart paid for something it did not need. Nothing is queued; this
  payment gets a `cancelled` enrollment row with
  `drop_reason = 'duplicate_seat_refunded'` recording that it bought a seat it
  never received, and the live seat still belongs to whoever paid for it first.

Both leave a `cancelled` row, so the status alone does not tell them apart --
`drop_reason` does. Check which case you are in before deciding anything:

```bash
psql $DATABASE_URL -c \
  "SELECT e.status, e.drop_reason, e.payment_id, e.student_id
     FROM \"<sacp-slug>\".enrollments e
    WHERE e.payment_id = '<payment_id>'"
```

`seat_unavailable_refunded` is the first case, `duplicate_seat_refunded` the
second. A child in the first case is in the queue for that session and will be
offered the next seat that frees up; the refund you are about to issue does not
take them out of it.

**No rows at all is a third case**, and it means the share could not be
computed: the marker is written only once the debt it stands for resolves, so an
unresolvable share leaves the payment with nothing recorded against it. Such a
row always carries `metadata.refund_manual_review`, which is why Step 1
searches on it. Treat it as the manual-review
path below -- decide the amount by hand -- and expect `refund_owed_cents` to be
0 rather than the share you are about to send. It is deliberately still
retryable: fix the underlying line item and the next delivery settles it
automatically.

In the first two cases the refund owed is this payment's share for that child,
and the procedure below is the same.

**Stripe's redelivery does not heal this.** The dedup claim in
`registry.webhook_events` commits in the same transaction as the settlement, by
design, so the retry is deduplicated away. The money is captured, the
enrollment is correct, and the refund is owed to nobody's queue. There is no
automated reader for this state until Leg 3 ships `ProcessRefunds`. Until then
it is cleared by hand, using the procedure below.

#### Step 1: Find the stranded rows

`payments` is tenant-scoped -- these rows are in the tenant's schema, not in
`registry`. Query per tenant:

```bash
psql $DATABASE_URL -c \
  "SELECT id, amount_cents, refund_owed_cents, refunded_cents,
          jsonb_pretty(refund_increments) AS increments,
          metadata->'refund_manual_review' AS manual_review,
          metadata->'refund_last_failure' AS last_failure,
          metadata->'pending_refunds' AS pending_refunds,
          metadata->>'stripe_account_id' AS account,
          stripe_payment_intent_id, completed_at
     FROM \"<sacp-slug>\".payments
    WHERE refund_owed_cents > 0
       OR jsonb_array_length(COALESCE(metadata->'refund_manual_review', '[]'::jsonb)) > 0
       OR metadata ? 'refund_last_failure'
       OR (status = 'refund_pending'
           AND COALESCE(metadata->'pending_refunds', '{}'::jsonb) = '{}'::jsonb)
    ORDER BY completed_at"
```

The second predicate matters: a debt that could not be recorded at all -- a
share the code could not compute, or one on a row that had already reached a
terminal refund status -- is flagged in `metadata.refund_manual_review` with
`refund_owed_cents` at zero. Searching on the amount alone misses exactly the
rows nobody else is going to catch. The last predicate is a row whose status
says a refund is pending while none is held: an old debt marked by status, or a
status gone wrong. A `refund_pending` row that does hold a pending refund is
not in this query; Stripe's `refund.updated` settles it.

`refund_owed_cents` is what is still owed and `refunded_cents` is what has
already gone back. `refund_increments` is the authority for **what to send**: a
JSON array of debts, each with its own `seq`, `cents`, and `settled_at`. Send
one refund per increment whose `settled_at` is null, **for that increment's own
`cents`** -- never for the `refund_owed_cents` total. The increments sum to the
total by construction, and sending the total is how one debt gets paid twice.

`account` is the seller account the payment was charged on. Every Stripe call
below goes to that account with `Stripe-Account: <account>`. It is the
account the payment recorded at creation, which is not necessarily the
tenant's current `stripe_connect_account_id`.

`pending_refunds` lists refunds Stripe answered `pending` that Registry is
waiting on. Leave those alone: `refund.updated` on the Connect endpoint
settles them, and a retry under the same key returns the held refund rather
than sending a new one.

`metadata.refund_last_failure` is the most recent refund attempt on this
payment that failed -- a capacity increment (paid from the payment step or the
webhook) or an approved drop's refund
(`Registry::DAO::Payment::record_refund_failure`). It holds `classification`,
`message`, and `at` (epoch seconds). Read `classification` before anything else:

| `classification` | Means | Do |
|---|---|---|
| `not_sent` | The request never left Registry. No money moved. | Fix the cause in `message`, then Step 3. Step 2 is still cheap insurance. |
| `unknown` | Stripe refused it, or the response was lost. Money may have moved. | Step 2 first, always. |

A `message` of the form `Stripe refund re_... on payment ... is failed` (or
`canceled`) is Stripe's answer for that one refund, either at once or later
through `refund.updated`. It is classified `unknown`; that refund moved no
money, but run Step 2 anyway before sending another.

**A drop's refund is not a capacity increment: Steps 3 and 4 do not apply to
it.** A drop has no increment, its row has no `refund_owed_cents` (a failure record
or its enrollment's `refund_status` is what lists it), and Step 3's
`refund:capacity:...` key would not match the drop's own. Run Step 2 first.
Then retry by resubmitting the drop's refund step, which reuses the key
`refund:drop:<payment_id>:<enrollment_id>`, so Stripe returns the earlier refund
rather than sending a second. If you must refund by hand instead, send exactly
what the drop step sends: `Stripe-Account: <account>`, the key
`refund:drop:<payment_id>:<enrollment_id>`, `payment_intent`,
`amount=<the enrollment's refund_amount_cents>` and
`reason=requested_by_customer`. Then set the enrollment's
`refund_status = 'processed'`; otherwise a later re-approval of the drop
refunds the family again.

The field is cleared automatically when a later refund on the same payment
succeeds, so a row that still carries it has had no successful refund since that
failure. A `pending` refund does not clear it. One failure is kept per payment,
so it is a lead, not the queue: a successful refund for one child on a shared
cart clears it even if another child's refund is still owed. The queue is
`status`, `refund_increments` and, for drops, the enrollment's
`refund_status = 'pending'`. When you settle a row by hand (Step 4), remove it
yourself:

```bash
psql $DATABASE_URL -c \
  "UPDATE \"<sacp-slug>\".payments
      SET metadata = metadata - 'refund_last_failure'
    WHERE id = '<payment_id>'"
```

A row with `refund_manual_review` set reached a state the automatic path could
not resolve and needs a human decision on the amount. Two causes, and they call
for different actions:

- **No line item for the child.** `calculate_enrollment_total` skips a child
  whose plan returns no price, so they ride along in the cart with nothing
  behind them. Decide the amount from what the family was actually charged.
- **A nonsense share.** The line item exists but is negative, which means a
  pricing plan is misconfigured -- `percentage_discount` is unbounded, so a
  plan above 100 produces one. Fix the plan as well as the refund, or it will
  keep happening. Do not simply refund the negative number.

Such a row stays in this query's results, and keeps its status, even when
`refund_owed_cents` is zero and every increment is settled, deliberately: the
flag is the only thing that keeps it here until someone acts on it.

#### Step 2: List refunds before issuing one

**Always list first.** The failure that stranded the row may have happened
after Stripe accepted the refund, so the debt can already be discharged:

```bash
curl -s https://api.stripe.com/v1/refunds \
  -u "$STRIPE_SECRET_KEY:" \
  -H "Stripe-Account: <account>" \
  -G -d payment_intent=<stripe_payment_intent_id>
```

**The `Stripe-Account` header is required.** These are direct charges on the
seller's account: `Registry::DAO::Payment` refunds through a client bound to
`metadata.stripe_account_id`, and `Registry::Service::Stripe::_request_async`
sends `Stripe-Account` on every request that client makes. Without the header
the request asks the platform account, where the PaymentIntent does not exist,
so it can never show a refund that did go out.

Act on what comes back:

| Result | Action |
|---|---|
| A `succeeded` Refund for the owed amount | The debt is paid. Settle the row (step 4). Do not re-issue. |
| A `pending` Refund | Leave it alone; re-issuing duplicates it. If Registry holds it in `pending_refunds`, `refund.updated` settles it. If not, re-check later and settle the row by hand (step 4) once it is `succeeded`. |
| A `failed` Refund | See the warning below. Do **not** re-issue blindly and do **not** change the status. |
| An empty list | Nothing reached Stripe. Only this case justifies issuing the refund. |

#### Step 3: Issue the refund, under the stable key

The key names one increment:

`refund:capacity:<payment_id>:<seq>` -- where `<seq>` is the increment's own
`seq` from `refund_increments`.

The key names the increment it pays for, so it never moves when new debt
arrives, and a genuinely new increment can never be folded into one already
sent. Retrying a failed attempt under the same key is safe and correct; that is
the whole point of it.

```bash
curl -s https://api.stripe.com/v1/refunds \
  -u "$STRIPE_SECRET_KEY:" \
  -H "Stripe-Account: <account>" \
  -H "Idempotency-Key: refund:capacity:<payment_id>:<seq>" \
  -H "Stripe-Version: 2024-12-18.acacia" \
  -d payment_intent=<stripe_payment_intent_id> \
  -d amount=<this increment's cents, NOT refund_owed_cents> \
  -d reason=requested_by_customer
```

**Send exactly these parameters and no others.** The automated refund
(`Registry::DAO::Payment::refund_async`) sends only `payment_intent`, `amount`
and `reason=requested_by_customer` under this key, on the seller's account.
Stripe refuses a reused idempotency key whose parameters differ rather than
folding it, so a hand-issued refund that adds a parameter (`reverse_transfer`,
`refund_application_fee`) or omits `reason` cannot share the key with the
automated attempt, and whichever runs second is refused. No
`refund_application_fee` means Stripe's default applies: Tamarou keeps its fee.

**Check:** the response's `status` is `succeeded`. A `pending` refund issued
by hand is not in `pending_refunds`, so Registry will not settle it: list it
again later and run Step 4 once it is `succeeded`. Its `refund.updated` is
stored unapplied in `registry.webhook_events`.

**One refund per unsettled increment.** Repeat this call for each element of
`refund_increments` whose `settled_at` is null, using that element's `seq` in
the key and that element's `cents` as the amount. Sending `refund_owed_cents`
under a single key is the shape that caused a double refund: the key moved as
the debt grew, so Stripe saw a key it had never seen and paid the whole
accumulated balance again.

> **Stripe prunes idempotency keys after 24 hours.** The key protects a retry
> made minutes later. It does **not** protect one made the next day: the same
> key sent after 24 hours is a brand new request and a second refund. Past that
> window, step 2's listing is the only thing standing between you and paying
> twice. List again immediately before sending, every time.

#### Step 4: Settle the row

Clear the obligation and move the status once the refund is confirmed
`succeeded`:

```bash
psql $DATABASE_URL -c \
  "UPDATE \"<sacp-slug>\".payments
      SET refund_owed_cents = GREATEST(0, refund_owed_cents - COALESCE((
              SELECT (e->>'cents')::int FROM jsonb_array_elements(refund_increments) e
               WHERE (e->>'seq')::int = <seq> AND e->>'settled_at' IS NULL), 0)),
          refunded_cents    = LEAST(amount_cents, refunded_cents + COALESCE((
              SELECT (e->>'cents')::int FROM jsonb_array_elements(refund_increments) e
               WHERE (e->>'seq')::int = <seq> AND e->>'settled_at' IS NULL), 0)),
          refund_increments = COALESCE((
              SELECT jsonb_agg(
                       CASE WHEN (e->>'seq')::int = <seq>
                              AND e->>'settled_at' IS NULL
                            THEN e || jsonb_build_object('settled_at', to_jsonb(NOW()),
                                                         'refund_id', to_jsonb('<re_...>'::text))
                            ELSE e END ORDER BY (e->>'seq')::int)
                FROM jsonb_array_elements(refund_increments) e), '[]'::jsonb)
    WHERE id = '<payment_id>'"
```

> **The `COALESCE`s are load-bearing, not tidiness.** When the subquery matches
> nothing -- an already-settled `seq`, or a mistyped one -- it returns SQL NULL,
> and Postgres's `GREATEST`/`LEAST` **ignore** NULL rather than propagating it.
> `GREATEST(0, NULL)` is `0` and `LEAST(amount_cents, NULL)` is `amount_cents`,
> so without them re-running this block **zeroes a live debt and records the
> entire cart as refunded**. The row then passes the status move below, leaves
> this queue, and can never be refunded again because
> `amount_cents > refund_owed_cents + refunded_cents` is false forever.
> `jsonb_agg` over zero rows is likewise NULL against a NOT NULL column.

The amount is derived from the increment rather than typed in, and every clause
is guarded on `settled_at IS NULL`.

**One increment per `seq`.** These scalar subselects raise `more than one row
returned by a subquery used as an expression` if two unsettled increments share
a seq -- and Step 5's append block is the only thing that can create that, since
the code always derives `seq` from `refund_seq + 1`. The code's own copy uses
`SUM(...) ... HAVING COUNT(*) > 0` and survives it; this one does not, and it
fails *after* Step 3 has already paid Stripe. Append with `refund_seq + 1`,
never a literal. Both matter: the code's copy
(`settle_refund_increment`) has the same guards and is idempotent because of
them. Without them, re-running this block double-counts the money returned, and
a mistyped `<seq>` moves the balance while leaving the increment still due — the
row's own one-row check passes in both cases.

Per increment, subtracting rather than clearing -- a debt that grew while the
refund was in flight must not be erased along with the part that was paid. Then
move the status **only once `refund_owed_cents` is zero and no
`refund_manual_review` remains**:

```bash
psql $DATABASE_URL -c \
  "UPDATE \"<sacp-slug>\".payments
      SET status = CASE WHEN refunded_cents >= amount_cents
                        THEN 'refunded' ELSE 'partially_refunded' END
    WHERE id = '<payment_id>'
      AND status IN ('completed', 'partially_refunded', 'refund_pending')
      AND refund_owed_cents = 0
      AND COALESCE(jsonb_array_length(metadata->'refund_manual_review'), 0) = 0
      AND COALESCE(metadata->'pending_refunds', '{}'::jsonb) = '{}'::jsonb"
```

The status is **derived, not typed**. Writing the literal `refunded` here is
wrong in the common case: this block's own `refund_owed_cents = 0` guard is
satisfied precisely when a partial discharge completes, so a hand-written
`refunded` would claim a full return of a cart that got part of one. That is
the ledger distinction Leg 3 reads. This is the same rule the automatic path
applies (`Registry::DAO::Payment::_apply_refund_result`): the full cart is
`refunded`, anything short of it is `partially_refunded`.

Check what the UPDATE reported, and read zero correctly -- it usually is not
concurrency:

| Reported | Means |
|---|---|
| 1 | the row moved |
| 0, and `refund_owed_cents > 0` | **the ordinary case**: increments remain. Go back to Step 3 for the next one. |
| 0, and `metadata.refund_manual_review` is set | the flag guard. Resolve it via Step 5. |
| 0, and neither of those | something else moved the status. Re-read the row before doing anything more. |

#### Step 5: Resolve a manual-review flag

A row with `refund_manual_review` set keeps its status even when
`refund_owed_cents` is zero and every increment is settled. That is deliberate
-- the flag is the only thing keeping the row in Step 1's results until a human
has decided about the share the code could not compute -- but it means **the row
has no exit until you provide one.** Nothing in the code clears this flag.

Work out what is actually owed for each entry in the array. If money is owed,
record it as a normal debt and settle it through Steps 2-4:

```bash
psql $DATABASE_URL -c \
  "UPDATE \"<sacp-slug>\".payments
      SET refund_seq        = refund_seq + 1,
          refund_owed_cents = refund_owed_cents + <cents>,
          refund_increments = refund_increments || jsonb_build_object(
              'seq', refund_seq + 1, 'cents', <cents>,
              'children', '[\"<child_id>\"]'::jsonb, 'settled_at', NULL)
    WHERE id = '<payment_id>'
      AND amount_cents > refund_owed_cents + refunded_cents"
```

> **Leave `status` alone.** The debt is `refund_owed_cents`, which Step 1 and
> `Registry::DAO::Tenant::unpaid_obligations` read. `_refundable_status` admits
> `completed`, `partially_refunded` and `refund_pending`, so the automated
> retries (the webhook redelivery and the parent-return path) still reach a row
> in any of them; only a row already `refunded` is out of reach, and its debt is
> then invisible to them. Do not write `refund_pending` here: it would tell the
> next reader a refund is pending with Stripe, and nothing is.
>
> This matters because the row it applies to is one the code itself produces:
> `flag_refund_manual_review` writes the flag on a terminal row deliberately,
> and Step 1's second predicate exists to surface exactly that.

The predicate is the code's headroom rule (`>`, on the sum of what is owed and
what has already gone back). If it matches no rows the cart has nothing left and
the discrepancy needs escalating rather than forcing. Unlike the code, this does
**not** clamp `<cents>` to the remaining headroom -- check
`amount_cents - refund_owed_cents - refunded_cents` yourself before running it,
or you will trip `payments_refund_total_check`, which constrains
`refund_owed_cents + refunded_cents` against the charge -- the per-column
bounds do not, and an earlier version of this note named one of them.

Enter **integer cents**. `payments_refund_increments_cents_integer` refuses a
decimal outright, so this is now an error at entry rather than a row that breaks
later -- before that constraint existed, the column rounded 130.50 to 131 while
the increment kept 130.50, and every subsequent `(e->>'cents')::int` threw on
that row forever, including one inside the settlement transaction.

Then, once nothing is owed, clear the flag and let the status move:

```bash
psql $DATABASE_URL -c \
  "UPDATE \"<sacp-slug>\".payments
      SET metadata = metadata - 'refund_manual_review'
    WHERE id = '<payment_id>' AND refund_owed_cents = 0"
```

Record the decision on the ticket before removing the flag -- once it is gone
nothing else remembers a human looked at it.

**Then go back and run Step 4's status statement.** Clearing the flag does not
move the status; nothing in the code does either, because
`settle_refund_increment` deliberately refuses to move a row while a flag is
set, and by the time you clear it there are no increments left to settle. A row
left here leaves Step 1's results, but its status still disagrees with its
money.

If the recording statement reports zero rows, check the status before assuming
a mistake. `flag_refund_manual_review` deliberately leaves a terminal row
terminal -- the preamble above says so -- and the recording statement's headroom
predicate will also refuse a cart with nothing left. Neither is operator error.
A row that is already `refunded` with its flag cleared and nothing owed is
finished; leave it.

#### A failed refund is NOT `refund_failed`

Never write `refund_failed`, or any status outside the seven the code knows:
`pending`, `processing`, `completed`, `failed`, `refund_pending`, `refunded`,
`partially_refunded`. As of the `payments-typed-obligation` migration the
database enforces this with a CHECK constraint, so an invented status is now
rejected outright rather than silently accepted.
The string appears nowhere in `lib/`, and it is in none of the three
classifiers that read this column:

| Classifier | Statuses | What it decides |
|---|---|---|
| `_money_has_moved` | `completed`, `refunded`, `partially_refunded`, `refund_pending` | whether a delivery may re-complete the row |
| `_refundable_status` | `completed`, `partially_refunded`, `refund_pending` | whether a refund may be issued at all |
| `_money_returned` | `refunded`, `partially_refunded` | whether any further seat may be granted |

Writing an unknown status does two bad things at once: the row is locked out
of every future refund, *and* the next Stripe redelivery sees an unsettled
payment and re-completes it.

Leave a failed refund's debt intact (`refund_owed_cents` still owed, status
unchanged), and record the failure **outside** the status column -- on the ticket, not on the
row. The status column is load-bearing for three classifiers; a note is not.

> **Step 4 has a consequence worth knowing.** Setting a row to `refunded` or
> `partially_refunded` puts it in `_money_returned`, which says the
> money went back for good. That is the intended state for a cart whose money
> went back, and it is why step 4 comes only
> after a `succeeded` refund is confirmed. Do not use those statuses to park a
> row you are still working on; leave its status alone.

### Charge idempotency

Every payment row carries `metadata.idempotency_token`, a UUID seeded by
`gen_random_uuid()` inside `Registry::DAO::Payment->create`. Intent creation
sends this token to Stripe as the `Idempotency-Key: pi-create:<token>` header.

Behavior by scenario:

- Repeated agreeTerms submit: the workflow step reuses the existing payment row
  (same token, same Stripe key). Stripe deduplicates and returns the original
  PaymentIntent. At most one charge is created for a given submission sequence.
- Retry after a decline: `rotate_idempotency_token` replaces the token with a
  fresh UUID and persists it before creating the new intent. The fresh key
  guarantees a genuinely new charge on the next attempt.

### Stripe retry settings for instalments

A family paying in instalments is billed by a Stripe subscription schedule on
the studio's own Stripe account. When an instalment's card keeps failing,
Registry acts only once Stripe has stopped retrying that invoice: it applies
the `missed_payment` policy the version was published with (`keep_and_owe`,
`end` or `grace`). Registry reads this from the `invoice.payment_failed`
event (or, if the webhook was lost, from the `instalment_reconcile` job
reading Stripe's open invoices): `next_payment_attempt` is null (no retry
left) and the invoice `status` is still `open`. It does not guess at retries
of its own, and dates the past-due mark from the time Stripe's event carries.

Each studio must set this on its own Stripe account (test mode first):

1. Retries: Billing > Revenue recovery > Retries (older accounts: Settings >
   Billing > Subscriptions and emails > Manage failed payments). Smart
   Retries or a custom schedule both work.
2. "If all retries for a payment fail": choose **Leave the subscription
   past-due**. Not "Cancel the subscription", not "Mark the subscription as
   unpaid", and not **Pause the subscription**: a paused subscription
   generates no further invoices, so later instalments silently stop
   billing. Under `keep_and_owe` and `grace` the later instalments keep
   billing and the invoice must stay payable, because the pay link Registry
   emails is that invoice's hosted page. Leave the failed invoice as it is:
   never void it or mark it uncollectible by hand (Registry then shows that
   month as closed and the family cannot pay it). Under `end`, Registry
   itself voids the open invoice once it has cancelled the schedule.
3. Do not turn on Stripe **Automations** for subscription payment failures.
   Stripe documents that with Automations `next_payment_attempt` is no
   longer set in `invoice.payment_failed` (it is set on `invoice.updated`),
   so every failed attempt would look like the last one. Registry will not
   end a place on an attempt count of one (it alerts the studio's admins
   instead), but under `keep_and_owe` and `grace` it would mark a family past
   due on their first declined card.
4. Keep the Connect webhook endpoint on API version `2024-12-18.acacia` (see
   3.2). Registry reads `invoice.subscription` and `invoice.payment_intent`
   from that version; a newer endpoint version moves both, and the
   instalment path then skips the event without a message.

**When Stripe makes one attempt and stops.** Stripe's own documentation lists
the cases where it does not retry, so the first decline is final and the
policy applies at once: no payment method on file, a hard decline code from
the issuer, an India-issued card, a disconnected Connect account, and
payment methods that do not retry (Cash App Pay, Amazon Pay). Under `end`,
Registry still refuses to end a place on a single attempt: it alerts the
admins, who end it by hand if the family really owes it. Under `keep_and_owe`
and `grace` the policy applies on that first decline.

**Stripe's own emails.** Stripe can send the family its own failed-payment
and "update your card" emails (Billing > Revenue recovery > Customer
emails). Those come from the studio's Stripe account and are separate from
Registry's: Registry's email goes out once Stripe has stopped retrying, with
the pay link, or for `end` to say the place has ended. Decide whether the
studio wants both.

**If Stripe cancels a schedule anyway.** Registry listens for
`subscription_schedule.canceled` and `customer.subscription.deleted` on the
Connect endpoint (add both in 3.2). When one names a schedule Registry made
for a place that is still active and still has instalments no invoice has
taken, the studio's admins get one alert: "Stripe cancelled the instalments
for <child> in <place>; N payments of $X are no longer scheduled. Nothing in
Registry changed." Registry does not end the place, refund, or make a new
schedule: an absent schedule says nothing about whether the family should
keep the place. The studio decides: collect the money some other way, or end
the place in Registry. A subscription cancelled directly in the studio's Stripe dashboard is
reported too: its deleted event still names the schedule, and should one ever
name none, Registry finds the schedule through the customer's schedules on that account. The two events for one cancel give one alert, and a
redelivery gives none. A cancel Registry asked for itself (a drop, an end or
a transfer) raises no alert, and neither does a place that already ended or a
schedule that finished billing every part.

---

## 7. Pre-launch Stripe test suite

A gated suite exercises the real Stripe Connect API against a `sk_test_`
key. It lives under `t/stripe-live/` and proves the direct-charge model, where
every tenant payment is made on the tenant's own connected account:

- `paid-enrollment.t` -- a paid enrollment is a direct charge on the tenant
  account (retrieved with `Stripe-Account`), with no `transfer_data` or
  `on_behalf_of`, carrying the plan's `application_fee_amount`; the charge is
  not on the platform account; `payment_intent.succeeded` settles once through
  the Connect endpoint (`/webhooks/stripe/connect`); a full or partial refund
  is made on the tenant account and leaves `application_fee.amount_refunded`
  at 0; the same idempotency key returns the same intent; plus the unready
  gate, a declined card, and the browser return.
- `in-studio-booking-payment.t` -- an in-studio booking's PaymentIntent is
  on the studio's account (retrieved with `Stripe-Account`), with
  `application_fee_amount` 2.5% of the amount and no `transfer_data` or
  `on_behalf_of`; paying and returning books the seats; retrying the payment
  step makes one PaymentIntent.
- `day-one-direct-charge.t` -- the live end of the PriceOps day-one journey:
  SACP, signed up holding Solo, takes a booking whose PaymentIntent on its
  connected test account (retrieved with `Stripe-Account`) carries Solo's 2.5%
  `application_fee_amount` and no `transfer_data`; the signed Connect
  `payment_intent.succeeded` completes the payment stamped with the Solo
  version, and the booker's entitlement is stamped with SACP's offer version.
- `instalment-schedule.t` -- the schedule for instalments two onwards is on
  the tenant account with the fee percent and no transfer destination, and is
  not found on the platform account.
- `helpers.t` -- the test helpers confirm and poll on the connected account,
  and an `sk_live_` key makes the suite refuse to run without sending a
  request.
- `connect-helper.t`, `connect-onboarding.t` -- test connected accounts and
  the onboarding flow.
- `platform-account-header.t`, `schedule-fee-precision.t`,
  `service-version.t` -- pinned Stripe behaviours the money path relies on.

Creating connected accounts needs a key with Connect write access; a
restricted key without it stops at `POST /accounts`.

To run:

```bash
STRIPE_SECRET_KEY=<sk_test_...> carton exec prove -lr t/stripe-live/
```

The suite skips cleanly when `STRIPE_SECRET_KEY` is unset or absent.
`Test::Registry::StripeConnect::available()` checks that the key matches
`^sk_test_`, and every network helper calls the same guard before making a
request -- a live key aborts rather than falls through.

The rest of day one needs no Stripe key. `t/priceops/day-one.t`, the
milestone's acceptance test, runs in full with the placeholder key, skipping
nothing, under `make test` and the milestone resolution command
(`make test && STRIPE_SECRET_KEY=ci_placeholder_not_a_stripe_key carton exec
prove -l t/priceops/day-one.t`): registry sells only Solo, SACP signs up
holding it, its admin sets up and schedules a class, and a booking holds its
seats with Solo's 2.5% fee quoted. The live direct charge is
`t/stripe-live/day-one-direct-charge.t`, run with an `sk_test_`
`STRIPE_SECRET_KEY`:

```bash
STRIPE_SECRET_KEY=<sk_test_...> carton exec prove -lv t/stripe-live/day-one-direct-charge.t
```

Run this suite once in test mode before switching SACP from test to live keys
(see step 5).
