# ABOUTME: Architecture Decision Record holding perigrin's rulings on workflow reach, tenant-authored workflows and the storefront choice.
# ABOUTME: Steps 5 and 6 of the PriceOps day-one chain read these rulings instead of each waiting on its own answer.

# ADR 004: How Workflows Reach Tenants, and Where the Storefront Choice Lives

**Status:** Accepted

**Date:** 2026-11-22

**Asked:** in the Claude Code session that executes the `priceops-day-one` chain,
<https://claude.ai/code/session_01V7rs98q3bwA7Cs9ZBpVuL5>, first in the
consolidated message of questions after chain-review round 1, then one question
at a time on 2026-11-22. perigrin answered each in that session; his answers
are quoted verbatim below.

---

## (a) How a later workflow reaches a tenant holding Solo

On day one the platform sells exactly one offer, Solo. Offer versions are
immutable, and each offer version buys one resource (`01a20417-1146`). Options
as `01a20415-69c6` states them: a new Solo version naming a set of workflows
(needs offers that buy several resources, which 1146 forbids today); each
workflow its own $0 platform offer (breaks "exactly one offer"); or a
data-driven set (breaks immutability).

Ruling: (a) A new Solo version lists the workflow set and holders move to it; the upgrade rule waits for real holders
Source: "(a) New Solo version" https://claude.ai/code/session_01V7rs98q3bwA7Cs9ZBpVuL5

Consequences:
- `01a20417-1146` (one resource per offer version) is relaxed before step 6
  so that an offer version may buy a set. Day one still sells a
  single-resource Solo.
  - Note (2026-11-26): superseded by perigrin's later ruling, "Yes it may
    grant every workflow, that grant should be built into the offer though
    so a later offer maybe only offers *some* workflows (e.g in-studio
    classes only)"
    (https://claude.ai/code/session_01V7rs98q3bwA7Cs9ZBpVuL5). Since no
    studio held Solo v1, the migration `solo-grants-workflow-set` publishes
    Solo v2. Its stored resource set lists payment processing and a run right
    for every shipped workflow except `tenant-signup` and
    `registry-storefront`. A workflow added later is granted only when an
    offer version lists it.
- How existing holders move to a new version (automatically when the new
  version is a pure superset, always automatically, or by opting in) is not
  decided. Asked about it, perigrin replied "Are there v1 holders?". There are
  none today, and at most SACP after step 6. He then ruled "Yes, defer it
  (Recommended)": the rule is decided when the first holder outside SACP
  exists.

## (b) Whether tenant-authored workflows need a run entitlement

Step 6 lets a tenant run a workflow only if it holds an entitlement to it. A
workflow the tenant authored was not bought from anyone. Options as
`01a20415-69df` states them: the right to create workflows covers running
them; authoring creates an entitlement the tenant grants itself; or they do
not run until the platform offers them.

Ruling (superseded 2026-12-10, see below): (b) The right to create workflows covers running the workflows the tenant authored
Source: "(a) Create right covers run (Recommended)" https://claude.ai/code/session_01V7rs98q3bwA7Cs9ZBpVuL5

The option letter in his answer is the letter the option carried when asked;
this record files it under question (b). The original consequence, kept for
history: step 6's gate admitted a workflow the tenant held an entitlement to,
or one the tenant authored, and authoring was itself gated by the
`workflow-creation` entitlement.

**Superseded (2026-12-10).** perigrin ruled that schemas are isolated sites and
that the create right does not cover running. The model now in force, from
SPEC ("Rulings", "Design", "Who an instance's right covers" and
"Runs the system starts"):

- **Provenance.** Every workflow row records the tenant that wrote it in
  `authored_by` (`registry` is the platform). The workflow definition and who
  may start it live in the schema that runs it. Provenance says only whose
  `run:<slug>` resource the run is a metered use of. Slug matching against
  `registry` decides nothing, except once, in the backfill.
- **One rule for every author.** `can_run` checks, in the author's schema, for
  a live right to `run:<slug>` whose `workflow_runs` allowance is not spent.
  The person's own right is preferred, since it is the more specific grant.
  The instance's right follows, and covers only the runners its version's
  `policies.run_audience` names (`staff`, `parent`, `anonymous`; absent means
  everyone). The first candidate with allowance left wins.
- **Default $0 internal right.** Authoring a workflow creates its `run:<slug>`
  resource, an internal offer with a `workflow_runs` meter at $0, and the
  tenant's own entitlement to it. Charging parents per run is a data change:
  publish a version with `run_audience: ["staff"]`, end the old entitlement,
  take one on the new version.
- **`workflow-creation` is an ordinary platform workflow.** Running Workflow
  Builder needs `run:workflow-creation` from `registry`. Losing it does not
  stop a tenant running what it wrote.
- **Lapse.** A registry-authored copy whose right lapses is disabled
  (`disabled_at`), not deleted, and is re-enabled on renewal or when terms
  are accepted. Edits and past runs survive. `can_run` is what refuses a run.
- **System-started runs always proceed.** The Stripe move webhook and the
  waitlist offer start runs with no person. They run even with no live right
  and are still metered, as `started_by: system`, against the right `can_run`
  would match, or unattributed (`no_entitlement`) when there is none.
- **Operators** count as staff for audience, but keep their own `operator`
  label for metering, so support runs do not spend staff allowances.
- **Shipped slugs are reserved (2026-12-23).** `workflow-creation` refuses a tenant any slug Registry ships, as a workflow or as `<slug>/...` templates, so a tenant-authored row cannot reach shipped pages its plan does not grant (#569, perigrin). What a stored row may run is still decided by its author and its right, never by comparing slugs.
- **A required holding (2026-12-16).** `requires_holding` is a second rule in the run gate: a workflow may require that the tenant hold a named registry resource (`Tenant->holds`), as `platform-fee-refund-exception` requires `operator`; NULL is no requirement.

SPEC is [the schema-isolation design](../superpowers/specs/2026-12-10-schema-isolation-design.md). The source for each ruling is the quotes it records,
perigrin, 2026-12-10, and his two rulings of 2026-12-11 (the audience and the
system-started runs).

## (c) Where a tenant's storefront choice lives as data

Today `storefront_workflow` (`lib/Registry.pm:1233-1235`) compares the slug
to `registry`: `registry` gets `registry-storefront` and every other tenant
gets `tenant-storefront`. Options: a column on `registry.tenants`, a
per-tenant setting, the run right the tenant holds, or the presence of the
workflow in the tenant's schema.

Ruling (superseded 2026-12-10, see below): (c) The run right the tenant holds: a tenant's storefront is the storefront workflow it is entitled to run
Source: "The run right held (Recommended)" https://claude.ai/code/session_01V7rs98q3bwA7Cs9ZBpVuL5

Original consequence, kept for history: the slug comparison stays until step
6's gate exists. It is then replaced by a lookup of the storefront workflow the
tenant holds. `registry` holds `registry-storefront` and studios hold
`tenant-storefront`, granted with Solo.

**Superseded (2026-12-10).** The storefront is the first of `registry-storefront`
and `tenant-storefront` that is present and enabled in the request's schema and
passes `can_run` for the instance (SPEC, "Storefront"). Presence in the schema
is the data, as the fourth option above offered, and the held right still
decides, through `can_run`. `registry` and studios are not told apart by slug.
