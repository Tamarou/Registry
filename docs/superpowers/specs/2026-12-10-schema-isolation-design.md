# Schemas as isolated sites: workflow rights and provenance

Status: draft for perigrin's approval (2026-12-10)
Replaces: ADR 004 rulings (b) and (c).
Closes: `01a2162b` (platform slug clash locks a tenant out) and `01a21632` (a tenant rebuilds a paid workflow; closed as intended).

## Intent

Each tenant schema works like a separate website. A run uses the workflow stored in that schema. Whether a person may run it is decided by data in that schema: the workflow row's roles and public flag, and the person's membership.

Nothing on the run path looks outside the schema. Authorship is a provenance record. It never grants or refuses anything. It says who wrote a workflow, and so who is paid when a paid workflow runs.

perigrin's words: "*running* workflows doesn't cross between schemas ... the authorship metadata is provenance (e.g. potentially who to pay for that run for paid workflows) but the workflow definition and *permissions* live within the schema itself"; "schemas are treated as if they're isolated websites".

## Rulings (perigrin, 2026-12-10)

- **Paid rights apply at install, not at run.** A paid platform workflow reaches a tenant's schema because the tenant holds its run right. Today `give_tenant_terms` and `copy_granted_workflows` already do this.
- **When an offer lapses, the workflow is disabled in the schema.** It is not deleted. When the right comes back, the workflow is enabled again.
- **A workflow a tenant builds itself is simply theirs,** whatever step classes it uses. `01a21632` closes as intended behaviour.

## Goals

- **No cross-schema reach on the run path.** The run gate and the storefront choice read only the request's schema.
- **Provenance on every workflow row.** It records who wrote the workflow: the platform (registry) for a copy of a registry workflow, or the tenant itself for one built with workflow-creation.
- **Lapse disables, renewal re-enables.** A disabled workflow is refused like a missing one. Its rows, its past runs and any tenant edits are kept.
- **Metering follows provenance.**
  - A run of a registry-authored workflow meters against `run:<slug>`.
  - A run of a tenant-authored workflow meters against `run:workflow-creation`.
  - This replaces `WorkflowRun->_run_right`, which asks the registry today.

## Non-goals

- Marketplace workflows written by one tenant for another. Provenance makes room for this, but nothing pays a tenant author yet.
- Changing who may author workflows. That stays the `workflow-creation` right, checked when the workflow is created; it is an install-time right like any other.
- Refreshing tenants' stale template copies (`01a25dfb-3ba6`). That issue is separate, though it touches the same copy code.

## Anti-goals

- A paid workflow must never keep running after its right lapses, beyond the reconcile delay below.
- A lapse must never lose a tenant's edits to its copy or break a past run's link to its workflow.

## Approaches considered

1. **Keep the run-time registry check alongside the schema data.** Rejected: it is the cross-schema reach this design removes, and it causes the slug clash.
2. **Delete the copy on lapse and re-copy on renewal.** Rejected by perigrin's ruling. Past runs point at `workflow_id`, and a delete would also drop the tenant's edits.
3. **Chosen: install-time rights, a disabled flag reconciled from current rights, and provenance on the row.**

## Design

### Schema change (one sqitch change, registry and every tenant schema)

- `workflows.authored_by text NOT NULL`: either `'registry'` or the authoring tenant's slug.
  - Backfill: a tenant row whose slug exists in `registry.workflows` gets `'registry'`; every other tenant row gets the tenant's own slug.
  - This backfill is the last time slug matching decides authorship.
- `workflows.disabled_at timestamptz NULL`: set when the run right lapses, cleared when it comes back.

### Writers

- Copying a platform workflow (`_copy_platform_workflow`) sets `authored_by = 'registry'`.
- `CreateWorkflow` sets `authored_by` to the current tenant's slug.
- Importing workflows into the registry schema sets `'registry'`.

### Run gate (`require_workflow_role`, `lib/Registry.pm`)

- Remove the `Entitlement->tenant_may_run` call.
- Find the workflow in the request's schema. Refuse it if it is missing or `disabled_at` is set.
- Then apply the existing public flag and roles checks unchanged.
- Delete `tenant_may_run` and `registry_has_workflow`, or keep them only where install code still needs them.

### Storefront (`storefront_workflow`)

- Pick the first of `registry-storefront`, `tenant-storefront` that is present and enabled in the tenant's schema.
- This is option "presence in the tenant's schema" from ADR 004 (c).

### Lapse and renewal

- `Tenant->copy_granted_workflows` already copies what a tenant newly holds. Extend it into a reconcile that also sets `disabled_at` on every `authored_by = 'registry'` row whose run right the tenant no longer holds, and clears `disabled_at` on rows whose right has come back.
- The recurring `expire_entitlements` job (every 5 minutes) calls the reconcile, and so does granting terms.
- So a lapse takes effect within about 5 minutes.
- Tenant-authored rows are never disabled by this reconcile. Losing `workflow-creation` stops new authoring, not running what the tenant already built.

### Metering

`WorkflowRun->_run_right` reads `authored_by` from the run's workflow row:
- `'registry'` gives `run:<slug>`;
- anything else gives `run:workflow-creation`.

### Documentation

Rewrite ADR 004 (b) and (c) to this design, citing the rulings above. Update its "Consequence" lines.

## Tests (builder's choice of files; behaviours that must hold)

**Slug clash:**
1. A tenant-authored workflow keeps running after registry gains a workflow with the same slug.
2. That tenant-authored workflow still meters against `run:workflow-creation`.

**Lapse and renewal:**
3. When a tenant's run right for a platform workflow lapses, the reconcile disables the tenant's copy, and the gate refuses it.
4. The disabled copy's past runs and any edits survive.
5. When the right is renewed, the copy is enabled again.

**Unaffected cases:**
6. A tenant-authored workflow is not disabled when `workflow-creation` lapses.
7. With no registry lookup on the run path, a public workflow and a role-gated workflow behave as they do today.

**Storefront:**
8. The storefront choice follows what is installed and enabled in the schema.

## Left to the builder

- Exact column names.
- Whether the reconcile is one method or two.
- Moving any remaining registry-reading helpers out of the run path.
- How the backfill handles a tenant row whose slug matches a registry workflow the tenant never held. Mark it `'registry'` and let the reconcile disable it.
