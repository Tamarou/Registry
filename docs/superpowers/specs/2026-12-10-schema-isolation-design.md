# Schemas as isolated sites: workflow provenance and can_run

Status: draft for perigrin's approval (2026-12-10)
Replaces: ADR 004 rulings (b) and (c).
Closes:
- `01a2162b`: a platform slug clash locks a tenant out.
- `01a21632`: a tenant rebuilds a paid workflow. Closed as intended: what a tenant builds is theirs.

## Intent

Each tenant schema works like a separate website, an *instance*. A run uses the workflow stored in that schema. Who in the studio may start it is decided by data in that schema: the workflow row's roles and public flag, and the person's membership.

Every workflow row records its **provenance**: who wrote it. Before a run starts, one check asks that author whether this instance may still execute the workflow. If it may, the workflow runs, the run is metered against that provenance, and the meter feeds billing.

perigrin, in his words:
- "*running* workflows doesn't cross between schemas ... the authorship metadata is provenance (e.g. potentially who to pay for that run for paid workflows) but the workflow definition and *permissions* live within the schema itself"
- "schemas are treated as if they're isolated websites"
- "Running workflows is a metered item … it's not just installation"
- "There is only one allowance needed `can_run:[workflow]` … where you look up the workflow via its provenance and see if your user on this instance is still allowed to execute that workflow … if yes, you run the workflow and then the meter is adjusted and that's reflected in the billing somehow"
- "workflow-creation is a workflow itself and running it is just a metered resource"

## Rulings (perigrin, 2026-12-10)

- **One check, `can_run(workflow)`, before every run.** It resolves the workflow's provenance and asks whether this instance may still execute that workflow.
- **Every run is metered against the workflow's provenance.** It is billed by the tenant's current PriceOps terms (perigrin: "Reflected in the billing based on the current terms from prices ops").
- **Workflow Builder (`workflow-creation`) is just another platform workflow.** Running it is what needs `run:workflow-creation`. A workflow the tenant built with it is the tenant's own. Its runs do not depend on the tenant still holding `workflow-creation`.
- **When an offer lapses, the tenant's copy is disabled, not deleted,** and it is re-enabled on renewal. Disabling hides the workflow. `can_run` is what actually refuses it.

## Goals

- **The run gate reads only the request's schema, plus one `can_run` question.** The question goes to the workflow's author. It never asks "does the registry have this slug?".
- **`can_run(workflow)` by provenance:**
  - **The platform (`registry`) wrote it:** the instance must hold the live run right `run:<slug>` from registry, and that right's allowance must not be spent. Use `MeteringEvent->remaining` when the version sets an allowance on `workflow_runs`.
  - **This instance wrote it:** yes. An instance may always run its own work.
  - **Another author** (a future marketplace): not built now. The same question goes to that author's grants. Until then, refuse.
- **Metering and billing follow the tenant's current PriceOps terms.** Each run records one `workflow_runs` event, labelled with the workflow slug, its provenance and who started it (`staff`, `parent` or `anonymous`). The event is attached to an entitlement:
  - platform-written: the entitlement that grants `run:<slug>`;
  - tenant-written: the tenant's current platform terms, the entitlement `give_tenant_terms` made.

  Billing is whatever that entitlement's offer version says. Its `offer_version_meters` row sets the unit price for `workflow_runs`, and its label filter can price only some runs, for example only `provenance: registry`. A version with no meter for runs records the run and charges nothing. `report_meter_events` already forwards to Stripe on these terms, so no new billing code is needed. Changing what a run costs is a new offer version, not a code change.
- **Provenance on every workflow row.**
- **On lapse, disable the copy; on renewal, re-enable it.**

## Non-goals

- Paying tenant authors (the marketplace). Provenance leaves room for it.
- Pricing tenant-written workflow runs. They are recorded, not limited.
- Refreshing tenants' stale template copies (`01a25dfb-3ba6`).

## Anti-goals

- A paid platform workflow must never run once its right has lapsed or its allowance is spent. There is no reconcile delay, because `can_run` runs on every start.
- A lapse must never lose a tenant's edits or break a past run's link to its workflow.
- A run must never go unmetered.

## Approaches considered

1. **Today's gate:** `tenant_may_run`, with its "registry has this slug" fallback, plus `_run_right`. Rejected:
   - it reaches across schemas by name, which causes the slug clash;
   - it meters tenant-written runs as runs of Workflow Builder.
2. **Rights checked only at install, with a disable reconcile.** Rejected: running is itself the metered use, so the right must be checked at run time.
3. **Chosen: provenance on the row, plus one `can_run` at run start, then the meter.**

## Design

### Schema change (one sqitch change, applied to registry and every tenant schema)

**`workflows.authored_by text NOT NULL`.** Holds `'registry'` or the authoring tenant's slug.
- Backfill: a tenant row whose slug is in `registry.workflows` gets `'registry'`; every other tenant row gets the tenant's own slug.
- Rows in the registry schema get `'registry'`.
- This backfill is the last time slug matching decides anything.

**`workflows.disabled_at timestamptz NULL`.**

### Writers

- `_copy_platform_workflow` and the registry import set `'registry'`.
- `CreateWorkflow` sets the current tenant's slug.

### `can_run`

`Registry::DAO::Workflow->can_run($db, $tenant_slug, $workflow)` returns true, or a refusal reason. It lives in the DAO and is the only cross-schema read on the run path.

- **`authored_by eq $tenant_slug`:** true.
- **`authored_by eq 'registry'`:** true only when both hold:
  - `Entitlement->may_run($db, $tenant_id, $slug)`;
  - `remaining(... 'run:<slug>', 'workflow_runs' ...)` is undef (no allowance) or greater than 0.
- **Otherwise:** a refusal reason.

### Run gate (`require_workflow_role`, `lib/Registry.pm`)

1. Find the workflow in the request's schema. Refuse it if it is missing or `disabled_at` is set.
2. Call `can_run`.
3. Apply the existing public flag and roles checks, unchanged.

Delete `tenant_may_run` and `registry_has_workflow`.

### Run start (`WorkflowRun->create`)

- Record the metering event from `authored_by`. For a platform-written workflow, use resource `run:<slug>` and the granting entitlement. For a tenant-written one, use the tenant's current terms entitlement. Either way, label it with the provenance.
- Remove `_run_right`.
- Call `can_run` again inside the same transaction as the run insert, so an allowance can't be overspent by two runs starting at once. Use an advisory lock per instance and slug, as the email allowance does.

### Storefront (`storefront_workflow`)

The first of `registry-storefront` and `tenant-storefront` that is present and enabled in the schema and passes `can_run`.

### Lapse and renewal

- Extend `Tenant->copy_granted_workflows` into a reconcile:
  - set `disabled_at` on each `'registry'`-authored row whose run right the tenant no longer holds;
  - clear `disabled_at` on each such row whose right has come back.
- The `expire_entitlements` job calls it, and so does granting terms.
- Tenant-authored rows are never disabled by it.

### Documentation

- Rewrite ADR 004 (b) and (c) to this design, citing the rulings above.
- Update the `workflow_runs` row in the metering spec (`2026-12-05-metering-design.md`) to say the resource follows provenance.

## Tests (behaviours that must hold)

**The slug clash (`01a2162b`):**
1. A tenant-written workflow keeps running after registry gains a workflow with the same slug.
2. Its runs meter with the tenant's provenance, not `run:workflow-creation`.

**Workflow Builder and tenant-written workflows:**
3. A tenant that loses `workflow-creation` can still run the workflows it wrote, but can no longer run Workflow Builder.

**Platform workflows:**
4. A platform workflow is refused at run start once its right lapses, with no delay.
5. It is refused once its `workflow_runs` allowance is spent. Two concurrent starts at the last unit admit exactly one.
6. The reconcile disables the lapsed copy and re-enables it on renewal. Past runs and edits survive.

**Unaffected and storefront:**
7. Public and role-gated workflows behave as today.
8. The storefront follows what is installed, enabled and passes `can_run`.

**Metering:**
9. Every created run records exactly one `workflow_runs` event whose labels carry the provenance.
10. That event is attached to the right entitlement, for both platform-written and tenant-written runs, so `report_meter_events` bills it at that version's `workflow_runs` price. Pin a version that prices only `provenance: registry` runs, and check that a tenant-written run is recorded but not forwarded.

## Left to the builder

- Exact column names.
- Where `can_run` lives, as long as it is in the DAO.
- The lock's key.
- The refusal message's wording. It should be plain, for example "This workflow is not included in your plan."
- Whether a tenant-written run's event row needs a `resource` value. If `metering_events.resource` is NOT NULL, use a stable name per tenant-written workflow, such as `own:<slug>`, and say so in the ADR.
