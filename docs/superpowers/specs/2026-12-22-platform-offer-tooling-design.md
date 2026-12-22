# Platform Offer Tooling

**Status:** Draft for perigrin's approval
**Date:** 2026-12-22
**Fixes:** the root cause in GitHub issue #579 (PriceOps re-audit, pillar 5)
**Decided in:** https://claude.ai/code/session_01V7rs98q3bwA7Cs9ZBpVuL5

## Intent

The platform's own offer, Solo, is the one priced thing in Registry that no tool
can change. All six Solo versions and every move of holders between them were
hand-written sqitch migrations (`solo-grants-workflow-set`,
`solo-grants-session-workflows`, `retire-old-workflows`, `solo-v5-metering`,
`retire-stale-workflows`). Each one duplicates `OfferVersion->draft` and `publish`
in SQL, skips `publish`'s checks, and moves holders without the workflow copying
that signup does. PriceOps pillar 5 says every change to the model and to a
customer's plan goes through tools against the single source of truth. This
design makes that true for the platform offer before real tenants hold it.

Four of the five Solo bumps were not pricing changes. They followed a shipped or
retired workflow, because a Solo version lists every workflow's run right one by
one. That couples shipping code to editing the pricing model, so most of the
fix is to separate the two.

## The rule (perigrin, 2026-12-22)

- **Existing tenants stay with what they agreed to.**
- **A change to which workflows Registry ships reaches every tenant automatically,
  at deploy.** Solo promises every workflow Registry ships; gaining or losing one
  is not a change of terms.
- **A pricing change** (price, platform fee rate, an allowance, a meter's price)
  **applies to new signups only.** An existing tenant moves onto it only by
  accepting it.

## Goals

1. Shipping or retiring a workflow never publishes a version of an offer tenants
   hold and never moves a holder.
2. A platform operator publishes a new Solo version for a pricing change through
   `offer-publishing`, the same tool tenants use for their own offers.
3. A tenant on older terms can see the current terms and accept them, through one
   DAO path that is the only way an entitlement moves between platform versions.
4. No future sqitch migration publishes an offer version or moves a holder (§6).

## Non-goals

- Withdrawing or force-ending an old pricing version. Old versions keep their
  holders indefinitely.
- Adding or removing meters, or adding new meter keys, through the tool. The
  `offer_version_meters.meter_key` CHECK stays; a new meter is still a migration
  plus code.
- The other #579 findings: role-only gates, the email gate failing open, metering
  gaps, instalment Stripe Prices.
- Tenants' own offers. Session-mode offers that can't be versioned are a separate
  finding.

## Anti-goals

- **A tenant's price, fee or limits change without their accepting.** This is
  the failure the work exists to prevent. Any path that does it is a bug, even
  in a migration.
- **The history of what a tenant could run at time T is lost.** Moving run rights
  into a bundle must not trade pillar 1 (immutable versions) for a mutable list
  with no history.
- **A second authoring path.** The operator's tool and the code that sets up the
  first Solo version must produce the same shape.

## Approaches considered

- **A. A bundle of shipped workflows (chosen by perigrin).** A Solo version grants
  a bundle resource, "shipped workflows", instead of listing each run right. A
  membership table records, append-only, when each workflow entered and left the
  bundle, and the deploy maintains it. Shipping or retiring a workflow changes
  membership only. Trade-off: what a version grants at time T reads the version
  plus membership at T.
- **B. Automatic copy-forward at deploy.** After `workflow import`, Perl
  publishes a new version with the new list and moves every holder of the old
  one. Every version stays a complete snapshot. Rejected: because tenants keep
  the terms they agreed to, several pricing lines are in use at once, and every
  shipped workflow would fork a new version on each line (3 lines × 10 shipped
  workflows = 30 versions).
- **C. Keep hand-written migrations behind a guard.** Rejected: it leaves pillar 5
  violated and keeps the coupling.

perigrin's 2026-11-26 ruling, that "the grant should be built into the offer …
so a later offer maybe only offers *some* workflows", still holds. The bundle
is named in the offer version, and a later offer can grant a narrower bundle or
an explicit list.

## Design

Every operator- or tenant-facing action below is a workflow, as every process in
Registry is (perigrin, 2026-12-22):
- publishing a version: `offer-publishing`;
- managing bundles: `resource-bundles`;
- accepting newer terms: `platform-terms-change`.

The DAO methods are what those workflows' steps call. They are not separate
entry points.

### 1. Bundles

- Bundles are created and edited through a workflow, `resource-bundles`, which
  only operators may run. Ending a membership closes its range and never deletes
  it. A later offer that grants only *some* workflows names a bundle made there.
- A bundle's members are run rights only (no `payment processing`, no
  `email sending`). An allowance on a member lapses with its membership: a
  workflow leaving the shipped bundle is the workflow leaving, not a limit
  changing.
- Once a published version names a bundle, that bundle's membership is fixed,
  with one exception: the shipped bundle, which changes only as §2 says. A
  narrower or different grant is a new bundle named by a new version, so an
  operator's edit never changes what an existing holder agreed to.
- A bundle is a `registry.resources` row (for example name `bundle:shipped
  workflows`, kind `unbounded`) plus membership rows in a new table,
  `registry.resource_bundle_members (bundle_id, resource_id, in_effect tstzrange)`:
  - append-only, except that an open range may be closed once;
  - enforced by trigger, like the other pricing tables;
  - members never overlap within a bundle;
  - cloned into every tenant schema like every other PriceOps table
    (`clone_schema` copies every table).
- **"A version grants resource R at time T"** becomes:
  - R is the version's `resource_id`; or
  - R is in its `offer_version_resources`; or
  - R is a member, in effect at T, of a bundle that either of those names.

  One definition of that rule, in the database, owns it, in whichever schema the
  version lives. Every reader of `offer_version_resources` uses it, in the DAO
  and in database functions alike. No reader keeps its own copy of the join.
- An allowance or meter may name a resource that a bundle covers. `publish`'s
  "allowances name covered resources" check uses the same rule at publish time.

### 2. Who is in "shipped workflows"

- **Members:** every workflow Registry ships as a file under `workflows/` that
  is not a draft and is not in `Registry::WorkflowDivergence::never_copied`.
  Membership is decided by the shipped files, for opening and closing alike,
  never by `registry.workflows` rows: a workflow the registry tenant builds in
  Workflow Builder is a registry row with no file, and is not shipped. This is
  the set `t/priceops/solo-lists-every-shipped-workflow.t` reads today.
- **`workflow import`** (the Workflow DAO, not a trigger) opens a membership
  for each such workflow that has none open, and closes the open membership of
  any workflow that left the rule. `never_copied` stays in Perl.
- **Only positive evidence closes a membership:** a full import of the shipped
  workflow files that loaded every file without error and found the workflow
  absent, a draft or `never_copied`; or the delete trigger below. An import of
  some files, or one in which any file failed to load, opens memberships and
  closes none. (Each file imports in its own transaction; there is no import
  transaction.)
- **Registry's own run rights go through the DAO.** Today a trigger on
  `registry.workflows` (`workflow_registry_run_right`) drafts and publishes
  registry's per-workflow offer in SQL on every insert of a registry workflow.
  Every path that creates one (import and Workflow Builder's `CreateWorkflow`)
  calls the same DAO path tenants' workflows use instead, and the trigger goes.
- **A workflow deleted in SQL** (as the retire migrations do) gets its membership
  closed by an `AFTER DELETE` trigger on `registry.workflows`, so a migration
  cannot leave a member pointing at nothing.
- **Fresh deploys:** sqitch runs before `workflow import`, so §3's migration
  seeds membership from v6's set before any workflow row exists. Import
  therefore decides who left the rule from the bundle's open members, not from
  workflow rows.
- `solo-lists-every-shipped-workflow.t` becomes "the bundle's open members equal
  the shipped workflows less `never_copied`".

### 3. Solo v7: the last migration that moves holders

- One migration publishes Solo v7. It is v6 exactly, plus the bundle **added**
  to its resource set. v6's explicit run-right list stays on v7.
  - Unchanged: price, payment plans, policies, meters, allowances and
    `payment processing`.
  - *(My call, from the builder check.)* The list stays because sqitch runs
    before `workflow import`, and the old release is still serving during a
    deploy. That release reads only `offer_version_resources`, and its reconcile
    sweep would disable every tenant's workflows if v7 granted them through the
    bundle alone.
  - With both forms, no release and no moment in the deploy sees a tenant lose a
    workflow.
  - Rights the explicit list grants to workflows later deleted are harmless,
    because there is nothing left to run. Later workflows arrive through the
    bundle.
- **Seeding the bundle:** the same migration opens one membership for each
  run-right resource in v6's set. This is the one migration that seeds
  membership. After it, `workflow import` keeps membership in step: it closes
  members that left the shipped rule and opens new ones.
- It moves v6 holders onto v7. This is a workflow-list change, so by the rule it
  moves everyone, and it is the last migration that moves holders.
- **Equality guard:**
  - It compares the old and new versions on every column of `offer_versions` and
    `offer_version_payment_plans`, not only `id, kind, fraction`.
  - It checks that v7's grants equal v6's, run rights included, so no tenant
    loses or gains a workflow in the move.
  - It refuses holders whose entitlement links a payment, as the earlier moves did.
- **The move itself:** it ends the old entitlement and inserts the new one, as
  the earlier migrations did. It stays SQL so the deploy runs it at the same
  moment as the rest of the schema.

### 4. Publishing a new platform version (pricing changes)

- `offer-publishing` stops refusing offers whose current version covers a resource
  set, carries allowances or meters, or names a bundle. The run belongs to the
  offerer, so on the platform tenant it versions platform offers; the
  platform-offer guard keeps tenants away from them.
- *(My call, from the builder check.)* Publishing a new version of a platform
  offer also requires the `operator` right (`Registry::Guard`), as the other
  cross-tenant tools do: `platform-fee-refund-exception`, `platform-revenue` and
  `platform-usage`. Today the operator right is held only by the registry
  tenant, so operators are exactly the registry tenant's admins. The check
  stops a tenant admin from publishing a platform offer, and it follows the data
  if the right moves.
- **A new version starts as a full copy of the current one:**
  - resource, resource set or bundle;
  - every payment plan column;
  - policies, conditions, allowances, and meters with their labels.
- **The operator can edit** what the existing steps edit: price and payment
  plans. Allowances, meters and everything else carry forward unchanged. Editing
  them is the job of the payment-systems design, which reshapes this workflow's
  steps (see Follow-on).
- Publishing goes through `OfferVersion->draft` and `publish` with all of
  `publish`'s checks. The new version becomes current, so signup offers it, and
  the old version keeps its holders.
- The test helper that publishes Solo with a raw `UPDATE`
  (`t/lib/Test/Registry/SoloVersion.pm`) is deleted. The Alex journey
  (`t/user-journeys/alex/05-publish-solo-version.t`) publishes through the
  screen, and asserts that existing holders are unchanged and a new signup gets
  the new version.

### 5. A tenant accepts newer terms

- **One DAO method:** `Tenant->move_platform_terms($db, $tenant, $grant)`, built from
  `accept_platform_offer`'s parts. In one transaction it:
  - ends the tenant's in-effect platform entitlement at instant T;
  - starts an entitlement on the new version and plan at T, with the new
    `terms_version`;
  - runs the same workflow copying and divergence rulings as `accept_platform_offer`;
  - reconciles.

  `Entitlement->accept`'s refusal of a second platform term stays. The move
  ends the old entitlement first, inside the same transaction, so the database's
  one-in-effect constraint holds.
- **Refusals:**
  - the target is not a current published platform version;
  - the tenant already holds it;
  - the plan is not one of the target version's plans.
- **Screen:** the tenant's billing or plan area shows their current terms. When
  a newer platform version exists, it shows that version's terms beside them,
  with what changes (price, fee, allowances), and an accept button.
  - This is a workflow (`platform-terms-change`), as every process in Registry is.
  - It requires the tenant admin role.
  - Nothing moves until the tenant accepts.
- **Admin action:** none. The platform operator cannot move a tenant onto
  pricing it hasn't accepted. The rule leaves no case where that is right.

### 6. No more pricing in migrations

- **New test:** `t/database/no-pricing-in-migrations.t` fails if any sqitch
  deploy script listed after `solo-v7-bundle` in `sqitch.plan` inserts into,
  updates or deletes from:
  - `registry.offers`, `offer_versions`, `offer_version_*`, `entitlements`;
  - `resource_bundle_members`.

  Membership is the DAO's and the trigger's job, not a migration's.
- **The rule it enforces:** no migration after v7 publishes a version or moves
  a holder. A migration may write those tables only to re-express terms that are
  already published in a new shape (an expand), with a guard proving the terms
  identical.
- **Exceptions:** an allowlist, one entry per such migration, each with its
  reason. It starts empty.

### 7. Related fix: looking up terms at a past time

`Entitlement::in_effect_sql` also requires `state = 'active'`. So once §5 moves a
tenant, `platform_terms_row_for_tenant` at a time before the move finds nothing
(#579, pillar 2). Moves make this lookup reachable, so it is in scope.

- Lookups at a past time use the entitlement's `in_effect` range, plus the
  states that mean "ended naturally or moved". The roster's rule that refunded
  or disputed entitlements don't count stays.
- A test ends an entitlement through §5, then resolves terms at a time before the
  move.

### 8. Docs

- `docs/guides/publishing-offers.md` §5 and `docs/architecture/priceops-model.md`
  describe what the tool now does:
  - the bundle;
  - which changes move tenants and which don't;
  - `platform-terms-change`.
- The model doc's "Metering is not built" is corrected while there.

## Follow-on: payment systems (a separate design)

perigrin's model (2026-12-22), to be designed next:
- **An offer mixes payment systems:**
  - revenue share;
  - recurring fee (membership, any cycle);
  - fixed price, optionally with instalments (access now) and/or layaway (access
    when paid);
  - usage: an allowance, then a hard stop or overage sold per unit or in packs,
    with conditions on buying overage (email needs a verified domain);
  - barter later.
- **One infrastructure for every seller:** the platform and tenants sell through
  the same offers and the same `offer-publishing` workflow.
- **An unpaid recurring fee pauses** what the offer grants, except its "runs while
  unpaid" set.
- **Moving up is immediate; moving down waits for the end of the paid cycle.**

This design must not rule any of that out. In particular, §5's move must not
assume a version has exactly one plan of one kind.

## Constraints

- Migrations are expand-only per PR (`t/database/migrations-expand-only.t`). The
  bundle table and the v7 move are expands. Any column or table dropped later
  goes in a later PR.
- There is no SQL outside `lib/Registry/DAO`. Workflow steps count as DAO.
- Old and new releases overlap during a deploy:
  - The old release reads run rights from `offer_version_resources`, and Solo v6
    holders keep working until v7 lands.
  - The new release must read both forms, because the function in §1 covers
    both.
- Stripe is the source of truth for billing (ADR 003). A new pricing version
  creates its own Stripe Prices where it carries metered meters (the
  `MeterBillingSetup` path), never by mutating existing ones.
- 100% pass rate, no skipped tests, no mocks of Registry's own code. Stripe stand-ins
  only via `local *Registry::Service::Stripe::*_async`.

## Left to the builder

- The exact bundle resource name and kind, and the membership table's column names.
- The layout of the `platform-terms-change` screens, within the design system.
- How `offer-publishing`'s screens present allowance amounts and meter prices.
- Which ended entitlement states §7's past-time lookup counts. The earlier moves
  used `expired` with an `ended_reason`; a §5 move must end in a state that
  lookup counts.
