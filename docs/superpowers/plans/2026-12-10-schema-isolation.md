# Schema Isolation (can_run by provenance) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Every workflow run passes one check, `can_run`: does the runner hold a live `run:<slug>` right from the workflow's author? Each run is then metered against that right and billed on the author's terms.

**Architecture:**
- **Provenance and the copy check.** Each schema's `workflows` row gains `authored_by` (the author tenant's slug) and `disabled_at`.
- **The PriceOps ledger.** Every author's PriceOps rows live in the author's own schema: registry's for the platform, a tenant's for its own workflows. `MeteringEvent` learns to read and write an author schema other than `registry`.
- **The run gate.** It drops the registry slug lookup (`tenant_may_run`) and calls `can_run`. `WorkflowRun->create` re-checks it under a lock and records the meter.

**Tech Stack:** Perl 5.42, Object::Pad, Mojolicious, Mojo::Pg, sqitch, carton, Minion.

**Spec:** `docs/superpowers/specs/2026-12-10-schema-isolation-design.md` (approved by perigrin, 2026-12-10). Read it before any task.

## Global Constraints

- No SQL outside `lib/Registry/DAO/` (workflow step classes count). `t/unit/no-sql-outside-dao.t` enforces it, and its allowlist may only shrink.
- Never mock Registry's own code. Mocks are only for third parties (Stripe via `local *Registry::Service::Stripe::*_async`, Render).
- TDD: a failing test through real production code first. Never skip or disable a test. Test helpers go in `t/lib/`.
- Pre-alpha: no backward compatibility needed. Delete what the spec retires.
- **Migrations:**
  - Each new sqitch change goes at the end of `sql/sqitch.plan`, with `[requires]` naming the current last change.
  - Regenerate the test schema with `make test-schema`.
  - Add the change to `@CHANGES` in `t/database/revert-round-trip.t`.
  - A change that touches tenant tables applies to `registry` and every tenant schema, following the existing pattern (see `sql/deploy/workflow-step-label.sql`). It must keep `registry.sync_tenant_code()` and `clone_schema` correct.
- **Commit trailer, exactly:**
  ```
  Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
  Claude-Session: https://claude.ai/code/session_01V7rs98q3bwA7Cs9ZBpVuL5
  ```
- **Test env:** `export PATH=/opt/perl-5.42.0/bin:$PATH EMAIL_SENDER_TRANSPORT=Test LANG=C.UTF-8 MOJO_PROXY=1 MOJO_CA_FILE=/root/.ccr/ca-bundle.crt STRIPE_SECRET_KEY=ci_placeholder_not_a_stripe_key`, then `carton exec prove -lr <files>`.
- **Refusal copy:** "This workflow is not included in your plan."
- **Default internal offer:** named "<workflow name>, internal use". It has a `workflow_runs` meter at `unit_price_cents = 0`, currency `usd`, and is held by the authoring tenant.

## Review Focus

1. **Platform workflow, offer lapsed mid-session.** A user on a later step of a run whose right lapsed is refused at the next step's gate with the refusal copy, not a 500. Test it in Task 5.
2. **Two schemas share a slug.** Tenant A authored `intake`, and registry ships `intake`. Each run uses its own author's right, and A's runs never touch registry's resource. Test it in Task 4.
3. **The person's right beats the instance's.** When a signed-in parent and the studio both hold `run:<slug>`, the event is recorded against the parent's entitlement. Test it in Task 4.
4. **Anonymous public workflows.** session-checkout, tenant-signup and the storefronts run on the instance's right with `started_by: anonymous`. When the instance has no right, the visitor gets the refusal page. Test it in Task 5.
5. **Building on a slug the studio already has.** A tenant authoring a workflow whose slug already has a `run:<slug>` resource in its own schema gets a clear refusal, not a duplicate resource. Test it in Task 2.

---

### Task 1: Provenance and disabled columns

**Files:**
- Create: `sql/deploy/workflow-provenance.sql`, `sql/revert/workflow-provenance.sql`, `sql/verify/workflow-provenance.sql`
- Modify: `sql/sqitch.plan`, `sql/test-schema.sql` (regenerated), `lib/Registry/DAO/Workflow.pm` (fields), `t/database/revert-round-trip.t`
- Test: `t/dao/workflow-provenance.t`

**Interfaces:**
- Produces:
  - `workflows.authored_by text NOT NULL` and `workflows.disabled_at timestamptz NULL`, in `registry` and every tenant schema.
  - Readers `Registry::DAO::Workflow->authored_by` and `->disabled_at`.
  - `registry.copy_workflow` copies `authored_by` unchanged, so a copy of a registry workflow says `'registry'`.

- [ ] **Step 1: Write failing tests.**
  - `backfill marks copies as registry's`: a tenant row whose slug is in `registry.workflows` has `authored_by eq 'registry'`.
  - `backfill marks the rest as the tenant's`: any other tenant row has `authored_by eq <tenant slug>`.
  - `registry rows are registry's`.
  - `a copy made after the change says registry`: `Tenant->_copy_platform_workflow` produces `authored_by eq 'registry'`.
  - `a new schema has both columns`: from `clone_schema`.
- [ ] **Step 2: Run them.** `prove -l t/dao/workflow-provenance.t`. Expected: FAIL, no column.
- [ ] **Step 3: Write the migration.** Add the columns with the backfill rule from the spec, then make `authored_by` NOT NULL. Add the DAO fields.
- [ ] **Step 4: Run it, then `make test-schema` and the revert round trip.** Expected: PASS.
- [ ] **Step 5: Commit.** "Record each workflow's author and a disabled flag in every schema"

### Task 2: A default $0 run right for tenant-authored workflows

**Files:**
- Modify: `lib/Registry/DAO/Workflow.pm`, `lib/Registry/DAO/WorkflowSteps/CreateWorkflow.pm`
- Create: the sqitch change `own-workflow-run-rights` (backfill)
- Test: `t/dao/own-workflow-run-right.t`

**Interfaces:**
- Consumes: Task 1's `authored_by`. The existing `Registry::DAO::Offer`, `Registry::DAO::OfferVersion` and `Registry::DAO::Entitlement->grant`, all run on the tenant's search path.
- Produces: `Registry::DAO::Workflow->grant_own_run_right( $db, $tenant, $workflow ) -> Registry::DAO::Entitlement`. It creates, in the tenant's schema:
  - the resource `run:<slug>`, with kind as for registry's run resources;
  - the offer "<name>, internal use";
  - one published version granting that resource, with a meter `{ meter_key => 'workflow_runs', unit_price_cents => 0, currency => 'usd' }`;
  - an entitlement to that version, `holder_tenant_id => $tenant->id`, open-ended.

  It joins the caller's transaction. It croaks "A workflow named <slug> already has a run right here" if `run:<slug>` already exists in that schema.

- [ ] **Step 1: Write failing tests.**
  - `authoring grants its own run right`: running `CreateWorkflow->process` for tenant T creates the resource, offer, version, meter (0, usd) and T's entitlement, all in T's schema, with none in registry. The new row's `authored_by` is T.
  - `authoring a slug that already has a run right refuses` (Review Focus 5): nothing is created.
  - `backfill gives existing tenant-authored workflows the same`: a tenant-authored row from before the change has its offer and entitlement after the deploy.
- [ ] **Step 2: Run them.** Expected: FAIL.
- [ ] **Step 3: Implement.**
  - Write `grant_own_run_right`.
  - Call it from `CreateWorkflow`, in the same transaction as the workflow insert.
  - Set `authored_by` to the current tenant's slug there.
  - The backfill migration creates the same rows in SQL for each tenant-authored row that lacks them.
- [ ] **Step 4: Run them.** Expected: PASS. Also run the existing CreateWorkflow tests.
- [ ] **Step 5: Commit.** "Give each tenant-authored workflow a $0 run right held by its author"

### Task 3: Metering reads and writes the author's schema

**Files:**
- Modify: `lib/Registry/DAO/MeteringEvent.pm`
- Test: `t/dao/metering-author-schema.t`

**Interfaces:**
- Produces:
  - `entitlement_for`, `allowance`, `remaining` and `record` accept a trailing `schema => $author_slug` option, default `'registry'`.
  - With `schema`, each reads `"$schema".entitlements`, `offer_versions`, `resources` and `offer_version_meters`, and `record` writes `"$schema".metering_events`.
  - `entitlement_for( $db, $holder, $resource_name, $meter_key, schema => ... )` takes `$holder` as `{ tenant_id => ..., user_id => ... }` (either may be absent). It prefers the user's entitlement when both match.
  - Existing callers that pass a tenant id string keep working: a non-hashref `$holder` means `{ tenant_id => $holder }`.
  - `record( $db, { ..., entitlement_id => $id }, schema => $s )` records against the given entitlement when one is passed, instead of looking one up.
- If tenant schemas lack `metering_events`, add it in a sqitch change: the same shape, without FKs to registry.

- [ ] **Step 1: Write failing tests.**
  - `email metering unchanged`: the existing `t/dao/metering*` suites pass untouched.
  - `record in an author schema writes there`: an event for tenant T's own `run:intake` lands in `T.metering_events`, and nothing lands in registry.
  - `remaining reads the author's allowance`: a T-schema version with `policies.allowances` on `run:intake` reports what is left.
  - `user right preferred` (Review Focus 3).
- [ ] **Step 2: Run them.** Expected: FAIL.
- [ ] **Step 3: Implement.** Quote the schema with `quote_identifier`, and keep every query in this DAO.
- [ ] **Step 4: Run them, plus every `t/dao/metering*` and `t/stripe/*meter*` test.** Expected: PASS.
- [ ] **Step 5: Commit.** "Metering reads and writes the author's own PriceOps schema"

### Task 4: can_run

**Files:**
- Modify: `lib/Registry/DAO/Workflow.pm`
- Test: `t/dao/can-run.t`

**Interfaces:**
- Consumes: Task 1's `authored_by` and `disabled_at`; Task 3's `entitlement_for` and `remaining` with `schema`.
- Produces: `Registry::DAO::Workflow->can_run( $db, $workflow, $runner ) -> ( $entitlement, $schema ) | ( undef, $reason )`.
  - `$runner = { tenant_id => <instance tenant id>, user_id => <signed-in user id or undef> }`.
  - `$schema` is `$workflow->authored_by`.
  - The check passes when `entitlement_for( ..., "run:<slug>", 'workflow_runs', schema => $schema )` finds a live grant, and `remaining` is undef or greater than 0.
  - `$reason` is one of `disabled`, `no_right` or `allowance_spent`.

- [ ] **Step 1: Write failing tests** (each names the spec behaviour):
  - `own workflow runs on its default right`.
  - `own workflow survives registry gaining the slug` (01a2162b, and Review Focus 2).
  - `losing workflow-creation keeps own workflows, refuses the builder`.
  - `platform workflow refused once the right lapses`.
  - `allowance spent refuses`.
  - `disabled refuses`.
  - `parent holding a tenant-sold right runs it; parent without is refused`.
  - `anonymous uses the instance's right`.
- [ ] **Step 2: Run them.** Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run them.** Expected: PASS.
- [ ] **Step 5: Commit.** "can_run: one rule for every workflow author"

### Task 5: The gate, run start and storefront use can_run

**Files:**
- Modify: `lib/Registry.pm` (`require_workflow_role` ~:880, `storefront_workflow` ~:1557), `lib/Registry/DAO/WorkflowRun.pm` (`create`, delete `_run_right`), `lib/Registry/DAO/Entitlement.pm` (delete `tenant_may_run` and `registry_has_workflow`)
- Modify: `templates/` (refusal page, if no fitting one exists)
- Test: `t/controller/workflow-can-run-gate.t`, `t/dao/workflow-run-metering.t`

**Interfaces:**
- Consumes: Task 4's `can_run`; Task 3's `record` with `entitlement_id` and `schema`.
- Produces:
  - `WorkflowRun->create( $db, $data )` takes the runner from `$data`: the instance from `current_schema()` and the user from `$data->{user_id}`.
  - It takes `pg_advisory_xact_lock(hashtextextended('can_run:' || <entitlement id> || ':' || <slug>, 0))`, re-runs `can_run`, and croaks `Registry::DAO::Entitlement::Refused` with the refusal copy when it fails.
  - It records one `workflow_runs` event, labelled `{ workflow, provenance, started_by }`, against the matched entitlement in the author's schema.

- [ ] **Step 1: Write failing tests.**
  - `the gate refuses a disabled workflow`.
  - `the gate refuses with no right`: 403, with the refusal copy in the body.
  - `mid-run lapse is refused at the next step, not a 500` (Review Focus 1).
  - `anonymous public workflows run and meter started_by anonymous` (Review Focus 4).
  - `public and role-gated workflows behave as before`: run the existing `t/controller/workflow*` and `t/security/workflow-route-authorization.t` unchanged.
  - `the storefront follows installed, enabled and can_run`.
  - `every run records exactly one event, with provenance in its labels`.
  - `two concurrent starts at the last allowance unit admit exactly one`: two DB handles, as `t/dao/metering*` concurrency tests do.
- [ ] **Step 2: Run them.** Expected: FAIL.
- [ ] **Step 3: Implement.**
  - The gate finds the workflow in the request's schema, refuses a disabled one, and applies public and roles as today.
  - It then calls `can_run` with `{ tenant_id => $c->tenant's id, user_id => current user id }`.
  - Delete `tenant_may_run`, `registry_has_workflow` and `_run_right`, and update their tests.
- [ ] **Step 4: Run them, then the whole suite (`make test`).** Expected: PASS.
- [ ] **Step 5: Commit.** "Run workflows only on can_run, metered against the matched right"

### Task 6: Disable lapsed copies, re-enable on renewal

**Files:**
- Modify: `lib/Registry/DAO/Tenant.pm` (`copy_granted_workflows`, renamed `reconcile_granted_workflows`; update its callers), `lib/Registry/Job/ExpireEntitlements.pm`
- Test: `t/dao/reconcile-granted-workflows.t`

**Interfaces:**
- Produces: `Tenant->reconcile_granted_workflows( $db ) -> { copied => n, disabled => n, enabled => n }`.
  - It sets `disabled_at = now()` on each tenant row with `authored_by = 'registry'` whose run right the tenant no longer holds.
  - It clears `disabled_at` on such rows whose right is held again.
  - It never touches tenant-authored rows.
  - `ExpireEntitlements` calls it after expiring.

- [ ] **Step 1: Write failing tests.**
  - `lapse disables the copy`.
  - `renewal re-enables it`.
  - `past runs and edits survive`.
  - `tenant-authored rows untouched`.
- [ ] **Step 2: Run them.** Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run them.** Expected: PASS.
- [ ] **Step 5: Commit.** "Disable lapsed platform workflow copies and re-enable them on renewal"

### Task 7: Record the design

**Files:**
- Modify: `docs/decisions/004-*.md` (rewrite rulings (b) and (c), cite the spec's rulings and its two builder calls), `docs/superpowers/specs/2026-12-05-metering-design.md` (the `workflow_runs` row: the resource is the author's `run:<slug>`, and the entitlement is the one `can_run` matched, in the author's schema)

- [ ] **Step 1: Edit both documents.**
- [ ] **Step 2: Commit.** "ADR 004: schemas as isolated sites, can_run by provenance"
