# Schemas as isolated sites: workflow provenance and can_run

Status: draft for perigrin's approval (2026-12-10)
Replaces: ADR 004 rulings (b) and (c).
Closes:
- `01a2162b`: a platform slug clash locks a tenant out.
- `01a21632`: a tenant rebuilds a paid workflow. Closed as intended: what a tenant builds is its own work, sold or not on its own terms.

## Intent

Each tenant schema works like a separate website, an *instance*. The platform is a tenant too (`registry`).

A run uses the workflow stored in the request's schema. Who in that instance may start it is decided by data in that schema: the workflow row's roles and public flag, and the person's membership.

Every workflow row records its **provenance**, the tenant that wrote it. Running a workflow is always a metered use of the author's resource `run:<slug>`, sold on the author's PriceOps terms. There is one rule for every author:
1. Before a run starts, `can_run` asks whether the runner holds a live right to that resource from the author.
2. If it does, the workflow runs.
3. The run is metered against that right.
4. Billing follows the offer version the right came from.

perigrin, in his words:
- "*running* workflows doesn't cross between schemas ... the authorship metadata is provenance (e.g. potentially who to pay for that run for paid workflows) but the workflow definition and *permissions* live within the schema itself"
- "schemas are treated as if they're isolated websites"
- "Running workflows is a metered item … it's not just installation"
- "There is only one allowance needed `can_run:[workflow]` … where you look up the workflow via its provenance and see if your user on this instance is still allowed to execute that workflow … if yes, you run the workflow and then the meter is adjusted and that's reflected in the billing somehow"
- "Reflected in the billing based on the current terms from prices ops"
- "workflow-creation is a workflow itself and running it is just a metered resource"
- "tenant customer signup is a workflow … and I can see a world where tenants make custom workflows that they then charge their customers per-run for … remember the platform is a tenant"
- "Let's say that there is a default that an internal workflow is metered at a price of $0"

## Rulings (perigrin, 2026-12-10)

- **One rule for every author, platform included.** `can_run(workflow)` resolves provenance and asks whether the runner still holds a live `run:<slug>` right granted by that author, with any allowance not spent.
- **Every run is metered and billed by the right's offer version.** That is the author's current PriceOps terms.
- **Default: an internal workflow is metered at $0.** When a tenant authors a workflow, it gets a `run:<slug>` resource and a default offer, $0 per run, granted to the tenant itself. To charge for the workflow, the tenant publishes a new version of that offer or a new offer for its customers. No code change is needed.
- **Workflow Builder (`workflow-creation`) is a platform workflow like any other.** Running it needs `run:workflow-creation` from registry. Workflows built with it are their author's own and run under their own `run:<slug>`.
- **When a right lapses, the runner's copy is disabled, not deleted,** and it is re-enabled on renewal. Disabling hides the workflow. `can_run` is what actually refuses it.

## Goals

- **No slug guessing.** The run path never asks "does registry have this slug?". It reads the request's schema, plus the author's PriceOps rows found through provenance.
- **`can_run(workflow, runner)`:**
  - **The author** is the workflow row's `authored_by` tenant. Its PriceOps tables live in its own schema: registry's for platform workflows, the instance's own for workflows it wrote.
  - **The runner** is the current instance (the tenant) and, when signed in, the current person. Entitlements already allow a tenant, user or family member as holder.
  - **The answer** is true when either holds, from the author, an entitlement in effect now that grants `run:<slug>`, and any `workflow_runs` allowance on its version is not spent (`MeteringEvent->remaining`).
  - **Examples:**
    - Registry sells `run:program-creation` to studios, so the studio holds it.
    - A studio sells `run:custom-assessment` to parents, so the parent holds it.
    - A studio's own admin workflow is held by the studio through its default $0 offer.
    - Registry's `tenant-signup` is held by whoever registry's offers grant it to. Today that is anonymous visitors, through the existing public path; see "Anonymous runs".
- **Metering:** each run records one `workflow_runs` event, attached to the entitlement `can_run` matched.
  - Labels: the slug, the provenance, and who started it (`staff`, `parent` or `anonymous`).
  - The version's `offer_version_meters` row prices it. A $0 or absent meter records the run and charges nothing.
  - `report_meter_events` forwards priced events to Stripe as it does today.
- **Provenance and the default offer for every workflow.** New and existing workflows alike.

## Non-goals

- Paying one tenant for runs of its workflow inside another tenant (a marketplace). The model allows it, since provenance names the author, but cross-tenant installs and payouts are not built.
- Screens for studios to price their own workflows. The default $0 offer is created, and pricing it is a PriceOps offer change done as data.
- Refreshing tenants' stale template copies (`01a25dfb-3ba6`).

## Anti-goals

- **No run without a live right.** No workflow runs unless its runner holds a live right from its author, and no run goes unmetered.
- **No overspent allowance.** A run never overspends an allowance, even when two runs start at once.
- **No lost history on lapse.** A lapse never loses edits or breaks a past run's link to its workflow.

## Approaches considered

1. **Today's gate:** `tenant_may_run`, its registry-slug fallback, and `_run_right`. Rejected:
   - it guesses authorship from slugs across schemas;
   - it meters tenant-written runs as runs of Workflow Builder;
   - a tenant can't sell its own workflow.
2. **Rights checked at install only.** Rejected: running is the metered use.
3. **Special-case the tenant's own workflows as always allowed.** Rejected by perigrin: tenants may charge per run, and the platform is a tenant.
4. **Chosen:** provenance on the row, a `run:<slug>` resource and default $0 offer for every authored workflow, and one `can_run` that checks the author's grants, then the meter.

## Design

### Schema (one sqitch change, applied to registry and every tenant schema)

**`workflows.authored_by text NOT NULL`.** Holds the author tenant's slug. `registry` is the platform.
- Backfill: a tenant row whose slug is in `registry.workflows` gets `'registry'`; every other row gets its own schema's tenant slug.
- This backfill is the last time slug matching decides anything.

**`workflows.disabled_at timestamptz NULL`.**

**Default offers for existing tenant-written workflows.** For each tenant-written workflow, the same change creates, in that tenant's schema:
- the `run:<slug>` resource;
- the default $0 offer;
- the tenant's entitlement to it.

Registry's existing `run:<slug>` resources and offers are unchanged.

### Authoring (`CreateWorkflow`)

1. Set `authored_by` to the current tenant.
2. In the same transaction, create in that tenant's schema:
   - the `run:<slug>` resource;
   - an offer "<workflow name>, internal use" with one version that grants it, with a `workflow_runs` meter at `unit_price_cents = 0`;
   - an entitlement to that version held by the tenant itself.
3. Do all of this through the existing Offer, OfferVersion and Entitlement DAOs, not new SQL paths.

### `can_run`

`Registry::DAO::Workflow->can_run($db, $workflow, $runner)` returns the matched entitlement, or a refusal reason. It lives in the DAO and reads the author's schema found from `authored_by`.

### Run gate (`require_workflow_role`, `lib/Registry.pm`)

1. Find the workflow in the request's schema. Refuse it if it is missing or `disabled_at` is set.
2. Apply the existing public flag and roles checks.
3. Call `can_run`. Refuse with a plain message, for example "This workflow is not included in your plan."

Delete `tenant_may_run` and `registry_has_workflow`.

### Run start (`WorkflowRun->create`)

1. Call `can_run` again inside the run's transaction, under an advisory lock per entitlement and slug, as the email allowance does.
2. Record the `workflow_runs` event against the matched entitlement.
3. Remove `_run_right`.

### Anonymous runs

Public workflows started by visitors with no session (session-checkout, tenant-signup, the storefronts) have no person to hold a right. For these, `can_run` checks the instance's right only. For example, the studio holds `run:session-checkout` from registry, and the visitor's run meters against it with `started_by: anonymous`.

My call: a person-held right only matters when someone is signed in.

### Who an instance's right covers (perigrin, 2026-12-11)

An instance-held right covers only the runners its version's audience names. The version's `policies.run_audience` is a non-empty list drawn from `staff`, `parent` and `anonymous`; when it is absent, the right covers everyone. The default internal offer leaves it absent. To sell a workflow per run to parents, a studio does three things:
1. Publishes a new version of its internal offer with `run_audience: ["staff"]`.
2. Ends its entitlement on the old version.
3. Takes an entitlement on the new version.

This is a data change, with no code. Publishing alone leaves the studio on the old version, because entitlements stay on the version they were granted on. Until the old entitlement is ended, `can_run` considers every in-effect instance right, so the old version's everyone-audience still applies.

`can_run` tries the candidates in this order and returns the first whose allowance is not spent:
1. The person's own right.
2. The instance's right, if the runner's `started_by` is in its audience.

So a person whose own pack is spent falls back to the instance's right when that right's audience includes them. A runner with no `started_by` is checked as `anonymous`.

### Runs the system starts (perigrin, 2026-12-11)

Some runs are started by the system in reaction to Stripe or internal events, not by a person. Today these are the Stripe webhook's `entitlement-stripe-move` and the waitlist offer's `session-checkout`. The Stripe move always proceeds, even with no live right. The waitlist offer is made only when `can_run` passes for a parent (`started_by: parent`) at the instance; otherwise the entry keeps waiting and no email is sent (ruling at final review). Both are metered:
- **Labels:** the event carries `started_by: system`.
- **Entitlement:** the event is recorded against the right `can_run` would match for the instance (with no audience restriction) when there is one. Otherwise it is recorded unattributed, with `reason: no_entitlement`.

The flag that marks a run as system-started is set only by server code at those call sites, never from request data. Stripe stays the source of truth: money that has already moved is always applied in Registry.

### Storefront (`storefront_workflow`)

The first of `registry-storefront` and `tenant-storefront` that is present and enabled in the schema and passes `can_run` for the instance.

### Lapse and renewal

Extend `Tenant->copy_granted_workflows` into a reconcile. It sets or clears `disabled_at` on registry-authored copies as the instance's rights lapse or come back.
- The `expire_entitlements` job calls it, and so does granting terms.
- Tenant-written workflows lapse only if their own offer is ended. The default $0 entitlement does not expire.

### Documentation

- Rewrite ADR 004 (b) and (c) to this design, citing the rulings.
- Update the `workflow_runs` row of the metering spec: the resource is always the author's `run:<slug>`, and the entitlement is the one `can_run` matched.

## Tests (behaviours that must hold)

**The slug clash:**
1. A tenant-written workflow keeps running after registry gains a workflow with the same slug (`01a2162b`).

**Authoring:**
2. Authoring creates the `run:<slug>` resource, the default $0 offer and the tenant's entitlement.
3. The tenant's first run of that workflow meters $0 against it.
4. The backfill gives existing tenant-written workflows the same.

**Workflow Builder:**
5. A tenant that loses `workflow-creation` can still run the workflows it wrote, but can't run Workflow Builder.

**Platform workflows:**
6. A platform workflow is refused at run start once the instance's right lapses, with no delay.
7. It is refused once its `workflow_runs` allowance is spent. Two concurrent starts at the last unit admit exactly one.

**Tenant-sold workflows:**
8. When a tenant sells `run:<slug>` of its own workflow to a parent at a price:
   - a signed-in parent holding it can run it, and the event is priced by that version;
   - a parent without it is refused.

**Lapse, anonymous runs and storefront:**
9. The reconcile disables a lapsed copy and re-enables it on renewal. Past runs and edits survive.
10. Anonymous public workflows run on the instance's right and meter `started_by: anonymous`.
11. The storefront follows what is installed, enabled and passes `can_run`.

**Metering:**
12. Every created run records exactly one `workflow_runs` event, attached to the matched entitlement, with provenance in its labels.

## Left to the builder

- Exact column names and the offer's display name.
- The lock's key.
- How `can_run` orders a person's right against the instance's when both match. Prefer the person's, since it is the more specific grant, and say so in the ADR.
- The refusal message's wording.
