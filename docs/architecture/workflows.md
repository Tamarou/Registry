# Workflows

Workflows are the backbone of Registry, representing the entire lifecycle of an
educational event or program. Each workflow is a series of steps that guide
users through processes like program registration, attendance tracking, or
progress reporting.

## Core Concepts

### Workflow Definition

A workflow consists of:
- A unique name and slug
- A description of its purpose
- A series of ordered steps
- A designated first step
- Who may run it: a `roles` list, or the `public` mark
- Optionally, a registry resource the running tenant must hold (`requires_holding`)

Workflows are usually defined by users via a Workflow construction workflow through the Registry Web UI. The system is bootstrapped using serialized workflows in YAML format for better readability and familiarity with other workflow systems (like Kubernetes, Ansible, or GitHub Actions).

Example workflow definition in YAML:

```yaml
name: Student Registration
description: |
  Handles the complete student registration process
  from initial application through confirmation.
slug: student-registration
# Who may run it. One of:
roles: [parent, admin, staff]
# public: true
# Optional: the tenant running it must hold this registry resource.
# requires_holding: operator

steps:
  - name: Initial Application
    slug: initial-application
    description: Student application form

  - name: Teacher Review
    slug: teacher-review
    description: Review of student application

  - name: Confirmation
    slug: confirmation
    description: Final confirmation of enrollment
    class: Registry::DAO::WorkflowSteps::RegistrationComplete
```

A step has no `template:` key. Its page is the file named
`<workflow-slug>/<step-slug>`: `themes/<version>/pages/<workflow-slug>/<step-slug>.md`
or `templates/<workflow-slug>/<step-slug>.html.ep`. See [Templates](templates.md).
A tenant may have its own version of a Markdown page: see
[A tenant's own page](pages.md#a-tenants-own-page).

A step may carry `metadata`, a mapping that home resolution and background
workflows read. It is stored in the step's `jsonb` column with its YAML types
(numbers stay numbers, booleans stay booleans) and `to_yaml` emits it back; a
step without it exports no `metadata` key. Metadata that is not a mapping is
refused at import with a message naming the workflow and the step.

## Workflow Components

### Roles and the Public Mark

Each workflow YAML declares one of:

- `roles`: a non-empty list of the application's roles (`parent`, `student`,
  `staff`, `admin` -- `Registry::DAO::User::USER_TYPES`). An unknown name, an
  empty list, or anything but a list is refused at import.
- `public: true`: anyone may walk into it. Only a YAML boolean `true` is the
  mark; `1`, `yes`, `"true"` and every false value are not.

Import enforces at most one: declaring both is refused, with the file named
in the error. `t/security/workflow-roles-cover-every-workflow.t` enforces at
least one for every shipped workflow; import still accepts a YAML with
neither.
`from_yaml` stores the entry on the `workflows` row (`roles`, `public`),
`to_yaml` round-trips it, and `copy_workflow` carries it into a tenant's
schema. A row with neither has no entry, and the gate refuses it (see "Who
may run a workflow" below).

A workflow may also declare `requires_holding`: the name of one of registry's
resources (for example `operator`) that the tenant running it must hold
(`Registry::DAO::Tenant->holds`). Import refuses a value that is empty, not a
single string, or names no resource in `registry.resources` exactly (so
`Operator` is refused). Absent means no requirement: the row stores NULL,
`to_yaml` round-trips it, and `copy_workflow` carries it into a tenant's
schema beside `authored_by`. `platform-fee-refund-exception` requires
`operator`.

### Who may run a workflow

The gate (`require_workflow_role` in `lib/Registry.pm`) guards every entry to
a workflow: the `/:workflow` routes, the routes that name their workflow in
the route rather than the URL (`/`, the drop and transfer approvals), and the
callcc leg, which names its target
workflow in another placeholder.

The decision for a fresh start is `$c->may_start_workflow($slug)`, which
renders nothing: the gate calls it and renders its refusal, and menus call it
per entry. In list context it answers `(1)` or `(0, $reason)`; in scalar
context, true or false. The answer is memoised in the stash per slug, for the
rest of that request only. It asks, in order:

1. Does the current tenant's own `workflows` row for the slug say who may run
   it?
   - the public mark admits anyone, signed in or not;
   - roles admit a user whose role in this tenant is one of them (an
     anonymous visitor is sent to log in, a signed-in user with another role
     gets 403; reason `role`);
   - anything else is refused 403 Forbidden, for everyone, admins included
     (reason `unknown`): a row with no roles (or an empty list) and no public
     mark, or no row at all in this tenant's schema. The gate never falls back
     to `registry`'s row, so `tenant-signup`, which no tenant is granted or
     copied, is refused on a tenant host, and one tenant's public copy never
     opens another's.
2. Is the row enabled? A `disabled_at` row is refused (reason `disabled`).
3. If the row sets `requires_holding`, does the request's tenant hold that
   resource (`Registry::DAO::Tenant->holds`)? If not, it is refused (reason
   `holding`), whoever asks: the public mark does not bypass it, and neither
   does an admin role in a tenant without the holding.
   `platform-fee-refund-exception` requires `operator`, so a tenant admin,
   or the platform admin acting as a tenant, is refused at the `GET`.
4. Does the runner hold a live right to `run:<slug>` from the workflow's
   author (`Registry::DAO::Workflow->can_run`; see "Run rights", below)? If
   not, it is refused (reason `no_right` or `allowance_spent`).
5. Everything above admitting, do the shipped pages under the slug declare an
   authority the requester lacks? `Registry::Guard::%PAGE_AUTHORITY` names a
   guard for each template whose authority is not the request tenant's own
   (`tenant-signup/*`:
   `request_on_platform`; `platform-fee-refund-exception/*` and
   `platform-revenue/index`, `platform-usage/index`: `operator`;
   `platform-tenants/index`, `platform-runbook/index` and
   `platform-settings/index`: `platform_admin`). A requester failing any guard of a
   `<slug>/...` template is refused 403 Forbidden (reason `authority`),
   whoever authored the row and whatever classes it names: a tenant admin who
   authors a `tenant-signup` row through `workflow-creation` gains nothing
   (#566). The public mark does not bypass it.

Refusals 2 to 4 answer 403 with "This workflow is not included in your plan."
and no run is created. This holds for an admin, an anonymous visitor to a
public workflow such as the storefront, a step POST on a run parked before the
right ended, and a callcc into the slug alike. A request inside a run already
started (a step URL, or a GET that resumes the visitor's own run) is not
refused for the allowance its own start spent; every other refusal still
applies to it. The tenant is the one the request resolves to (`$c->tenant`),
so a form `__tenant_slug`, an `X-As-Tenant` header or an `as-tenant` cookie
naming another tenant borrows nothing. The header and cookie work only on
the platform's own address: a host that names no tenant, or names `registry`.
On a tenant's subdomain or custom domain, verified or not, they are ignored
(`docs/specs/custom-domains.md`, "Acting as another tenant"). A lookup that errors refuses and is
logged: the gate fails closed. The platform tenant `registry` passes the same
way, by holding its own run rights and resources, never by a slug check.
`t/security/workflow-run-requires-entitlement.t` and
`t/security/operator-workflows-need-the-holding.t` prove each case.

A slug with no row and no legacy `{slug}/index` template is a 404 before the
gate runs. A refused request creates no run.

A `{slug}/index` template is the workflow's landing page: it renders with no
run, from the first step's `landing_data`, which `Workflows#index` tells who is
asking (`requester => { user, role, tenant }`). A page whose authority is not
the tenant's answers 403 from its `landing_data` (a `Registry::Refusal`, with no
data) even when the gate admits the slug, and its template declares the same
guard on its first line, `% page_requires('<guard>')`, which throws the refusal
for `around_action` to render as 403 before any of the page renders. The
renderer asks `%PAGE_AUTHORITY` too, so a page that loses its declaration is
still refused. The step classes behind those pages
(`SignupPlace`, `TenantPayment`, `RegisterTenant`, the attendance-check sweep)
refuse in a schema that is not the platform's before they read anything.

The platform's screens are page workflows of one step each, a subclass of
`PlatformPage`: `platform-tenants`, `platform-runbook` and `platform-settings`
(roles `[admin]`, guard `platform_admin`) and `platform-revenue` and
`platform-usage` (roles `[admin]`, `requires_holding: operator`, guard
`operator`). Each `landing_data` reads through the DAO its old `/platform/*`
route read, for a requester its guard admits. A page step says `page_only`, so
`POST /<slug>` answers 405 with `Allow: GET`, creates no run and changes
nothing. The old GETs redirect (`/platform/tenants` to `/platform-tenants`, and
so on) behind the guards they always had; the POSTs (`/platform/settings/:key`,
`/platform/usage/limits/:resource_id/:meter_key`) stay routes, return to the
page, and answer a refused value 400 on the page itself. `/platform/jobs`
(Minion) stays a route. These pages are served only where the workflow row is,
the platform's schema, so an admin of another tenant holding `operator` is not
served revenue or usage on its own host, as the old routes would have.

The gate checks the slug, not the run. A step URL (`/:workflow/:run/:step`,
including Stripe's return to it) and a callcc's source run are served only
when the run belongs to the URL's workflow in this tenant's schema; any other
run id is a 404, so a run of an admin-only workflow cannot be continued
through a public slug, nor its existence confirmed. Runs the
`ContinueWorkflowRun` job or the Stripe Connect webhook create never pass
through these routes. A workflow a step starts internally through
`Registry::Utility::WorkflowProcessor` (the transfer and drop processing that
`ProcessAdminTransferDecision` and `ProcessAdminDropDecision` start) is not
gated itself: it is gated by the entry to the outer workflow whose step
starts it. The hard-coded `%ROLES` map that
`lib/Registry.pm` once held is gone; the rows are the only source.

A tenant-chosen registration workflow (a project's `registration_workflow`
metadata) stays reachable because its YAML carries the public mark, as
`summer-camp-registration`'s does. A workflow a tenant writes through
`workflow-creation` gets that authoring workflow's own roles. That is an
inference, not a ruling: no ruling says which users may run a tenant's own
workflow. It fails closed, admitting no one the authoring workflow would not.

#### Run rights: what a runner is entitled to run

Schemas are isolated sites. Each workflow row records its author in
`authored_by` (`registry` is the platform), and running it is a metered use of
the author's resource `run:<slug>` (ADR 004, rulings (b) and (c), and
[the schema-isolation design](../superpowers/specs/2026-12-10-schema-isolation-design.md)).

- **The check.** `Registry::DAO::Workflow->can_run($db, $workflow, $runner)`
  reads the author's schema, found from `authored_by`. It tries the person's
  own right first, then the instance's right when the runner's `started_by`
  (`staff`, `parent`, `anonymous`, `operator` or `system`, derived on the
  server, never from the request; `operator` counts as staff for the audience
  only) is in the version's `policies.run_audience` (absent means
  everyone). The first right in effect now, with its `workflow_runs`
  allowance not spent, wins and is returned as the matched entitlement.
  `WorkflowRun->create` checks again under advisory locks on tenant and slug,
  then (when there is a person) user and slug, tenant first, and records one `workflow_runs` event against that entitlement.
  The name must match exactly.
- **Tenant-authored workflows.** Authoring (`CreateWorkflow`) sets
  `authored_by` to the tenant and creates, in its schema, the `run:<slug>`
  resource, an internal offer whose version grants it with a $0 meter, and
  the tenant's own entitlement. The `workflow-creation` right covers creating
  only: losing it leaves the tenant's own workflows runnable.
- **Runs the system starts** (the Stripe move webhook, the waitlist offer)
  proceed without an audience check, and are metered as `started_by: system`.
  The waitlist offer is made only when `can_run` passes for a parent at that
  studio; otherwise the entry keeps waiting and no email is sent.
- **Lapse.** `Registry::DAO::Tenant->reconcile_granted_workflows` (run by the
  `expire_entitlements` job and after a workflow import into `registry`; accepting
  terms does the same for that tenant) copies each granted workflow that the tenant
  lacks, sets `disabled_at` on
  a registry-authored copy whose right the tenant no longer holds, and clears
  it on renewal. Nothing is deleted.
- **One at a time.** A holder holds at most one in-effect run right per
  workflow, whatever the payment plan. The `entitlement_one_run_right` trigger
  enforces this in `registry`, looking through set versions. An ended right
  never blocks its successor.
- **The backfill** (`workflow-run-entitlements`). `registry` holds one run
  right per workflow in `registry.workflows` at deploy, through its own
  per-slug offer to itself (`holder_is_offerer`), as the bootstrap seeded the
  five product-design rights. Those five are reused, never duplicated.
- **At import** (`registry-run-right-at-import`). A trigger on
  `registry.workflows` grants `registry` the run right to each workflow
  inserted there, the same way, so a fresh database (which imports after
  deploy) and every later import leave `registry` able to run its own
  workflows. Its deploy also grants any workflow imported since the backfill.
- **How a new workflow reaches a Solo holder.** perigrin's ruling (a) in
  ADR 004: "(a) New Solo version". A new Solo version lists the workflow set
  as a set version, and holders move to it. So far a migration publishes each
  such version, and since v3 the same migration moves the active holders at
  the same price. The sweep (see Lapse) then copies what is new to them.
  When a holder outside SACP exists, perigrin decides whether that stays the rule.
- **Tenants hold their run rights through Solo.** The version in force, v8
  (`solo-grants-offer-withdrawal`), lists a run right for every shipped workflow
  that `Registry::WorkflowDivergence::never_copied` does not name, the page
  editor (`run:page-editor`) among them. Those it names are `registry`'s: the
  signup funnel, the apex storefront, the platform's screens and its home. A
  tenant gains the rights by accepting Solo at signup. The backfill refuses to deploy while any
  studio tenant holds workflow copies, naming each. Production has none.
  A dev database with a seeded SACP tenant must re-create it (see
  `sql/seed/README.md`).

**Changing who may run an existing workflow ships a migration.** `from_yaml`
returns an existing row unchanged and a tenant's copies are written only by
`copy_workflow` when the tenant accepts an offer, so editing a YAML's `roles` or `public` alone
changes only fresh databases. The change needs a sqitch migration that
updates `registry` and every tenant schema, looping over `registry.tenants`
as `workflow-roles-data` does. Clearing the stored workflow so import rebuilds
it, as `entitlement-stripe-move-adds-dispute-step` does, reaches `registry`
only; the tenants' copies still need the update.
`t/dao/workflow-roles-data.t` fails for a shipped YAML whose entry disagrees
with the row migrations carried forward, and
`t/security/workflow-gate-closed-by-default.t` proves the gate's refusals.

### Workflow Steps

A workflow step is a single unit of work that users interact with. Each step is defined by:
- A unique slug (within the workflow)
- A description
- Metadata (JSON)
- A dependency on a previous step (used for ordering)
- A class name (for specialized steps)

The database stores steps with references to their workflow and dependencies:

```sql
CREATE TABLE IF NOT EXISTS workflow_steps (
    id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
    slug text NOT NULL,
    description text NULL,
    workflow_id uuid NOT NULL REFERENCES workflows,
    template_id uuid REFERENCES templates, -- not used any more
    metadata jsonb NULL,
    depends_on uuid REFERENCES workflow_steps,
    class text NULL,
    created_at timestamp with time zone DEFAULT now(),
    UNIQUE (workflow_id, slug)
);
```

#### Specialized Workflow Steps

A key feature of Registry's workflow system is the ability to create specialized workflow step classes. These classes inherit from `Registry::DAO::WorkflowStep` and override the `process` method to implement custom logic.

Examples of specialized workflow steps include:
- `Registry::DAO::WorkflowSteps::CreateUser` - Creates a user account
- `Registry::DAO::WorkflowSteps::RegisterTenant` - Sets up a new tenant in the system

Specialized workflow steps allow for complex business logic to be encapsulated within a workflow step, making workflows more powerful while keeping their definition simple.

**Which classes a step may name.** A step's `class` is accepted only if it is `Registry::DAO::WorkflowStep` itself or a module shipped under `lib/Registry/DAO/WorkflowSteps/` (`Registry::WorkflowStepClasses::is_allowed`). The list is derived from that directory, located from the allowlist module's own file rather than `@INC`, so adding a step class means adding its file there. Every write of the column goes through the check: `WorkflowStep->create` (and so `Workflow->add_step`, `from_yaml` and the workflow-creation workflow, which checks every submitted step before storing any) and `WorkflowStep->update`. A tenant composes allowed steps; it never names code. The decision and its alternatives are recorded in [ADR 002](../decisions/002-workflow-step-class-allowlist.md).

Loading is checked too, because a stored row is not trusted: it may predate the creation check, have been written around the DAO, or sit in a tenant schema's own `workflow_steps`. `WorkflowStep->find` refuses a stored class outside the allowlist before loading anything, loads an allowed one with `Module::Runtime::require_module` (never a string `eval`, which would run the column as Perl), and refuses a loaded class that is not a `Registry::DAO::WorkflowStep` before its constructor runs. The caller sees `find` die with "'<class>' is not an allowed workflow step class" (or "<class> is not a workflow step"); a workflow whose first step is refused cannot be started, and `Registry::WorkflowProcessor->new_run` leaves no run behind for it.

### Outcomes

Outcomes define what successful completion of a workflow step looks like. They specify the data that needs to be collected and validated at each step of a process.

Outcomes are defined in JSON format:

```json
{
  "name": "Student Registration",
  "description": "Collect essential student information",
  "fields": [
    {
      "id": "studentName",
      "type": "text",
      "label": "Student Name",
      "required": true
    },
    {
      "id": "gradeLevel",
      "type": "select",
      "label": "Grade Level",
      "required": true,
      "options": [
        "k: Kindergarten",
        "1: First Grade",
        "2: Second Grade"
      ]
    }
  ]
}
```

### Templates

Templates define how workflow steps are presented to users. They are HTML templates that:

- Display forms for data collection
- Show progress and status information
- Present relevant information to users
- Handle user interactions

They are files, found by name. See [Templates](templates.md).

### Validations

Validations define how system state is validated at each step of a workflow. See the [validation system documentation](validation-system.md) for details on:

- Field-level validations
- Business logic validations
- Validation templates

## Workflow Execution

### Workflow Runs

When a user interacts with a workflow, a workflow run is created. The run tracks:
- The workflow being executed
- The current step
- The user performing the workflow
- Data collected throughout the workflow
- A reference to a continuation workflow (if applicable)

```sql
CREATE TABLE IF NOT EXISTS workflow_runs (
    id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
    workflow_id uuid NOT NULL REFERENCES workflows,
    latest_step_id uuid REFERENCES workflow_steps,
    continuation_id uuid NULL REFERENCES workflow_runs,
    user_id uuid NULL REFERENCES users,
    data jsonb NULL,
    created_at timestamp with time zone DEFAULT now()
);
```

Workflow runs maintain a JSON document of collected data, which is updated as users progress through the workflow steps.

#### The record of processed steps

Each time a step of a run is processed, `workflow_run_steps` gets one row (`Registry::DAO::WorkflowRunStep`), whoever
runs it. It is in the schema of the run, and the rows of a run are deleted with it.

To find out what happened to a run, take its id from the address (`/<workflow>/<run id>/<step>`) and list its steps, oldest first:

```sql
SET search_path TO <the tenant's slug>, public;   -- registry for a signup, and for the platform's own runs

SELECT processed_at, step, outcome, person_id, client_id, job
  FROM workflow_run_steps
 WHERE run_id = '<run id>'
 ORDER BY processed_at, id;
```

The last row says what happened last. `person_id` is the `id` in `users` of that schema, or in
`registry.users` for an operator who acts for the tenant. For the reason of a `failed` row, look in the server's log at
that time, or, when `job` is filled, at the job's result (`minion_jobs`). What a release without this
table processed has no row.

| Column | Holds |
|---|---|
| `run_id`, `step` | The run, and the step's slug |
| `processed_at` | When |
| `person_id` | Who is signed in. Empty for a visitor and for a job |
| `client_id` | The app that did it for that person, when it came through the connector |
| `job` | The task's name, when a job ran the step |
| `outcome` | `moved`, `stayed`, `refused` or `failed` |

It holds no answer and no message: those are in the run, or on the page, and nowhere else.

The outcome is the first of these that is true:

1. The step died, or its promise was rejected: `failed`.
2. The step returned `step_outcome`: that, which is `refused` or `stayed`.
3. It returned `errors` or `_validation_errors`, or `template_data` with a filled `errors`: `refused`.
4. It answered `stay`, or `retry` (or `redirect`, or itself as `next_step`): `stayed`, also when the run stood on it already.
5. The run now stands on the step: `moved`.
6. Otherwise `stayed`: the run was moved on by somebody else while the step worked.

A step that did its part but could not finish its work at Stripe returns `retry => "why"`. What else it gave is saved, the
run stays on it, and `process` returns `retry` to its caller: the controller queues `continue_workflow_run`, and an attempt
of that job fails, so that Minion makes another. With `errors` it is a refusal, of which nothing is saved, and `retry` is
returned all the same. The step is processed again from the start, so whatever it asks of Stripe has an idempotency key.
`revise` has no retry: a step that needs one must not be named by `revises`.

A step whose page shows a refusal in any other way than `errors` returns `step_outcome => 'refused'`, as `SignupPlace`
and `PageEditor` do. A step that takes answers but makes something else of a part, and says so only through
`template_data`, returns `registry_says` with its `stay` too: a list of sentences in Registry's own words, which hold no
typed text but dates and times. An app gets these as `notice`, and never `template_data`. No form can send either name, no run stores it, and a step that returns another word dies.

`WorkflowRun->process( $db, $step, $data, $by )` and `->revise( $db, $at, $slug, $data, $by )` write the row. `$by` is
who does it: `{ person => $id, client => $id, job => $name }`, each optional. Pass ids and names there, never what
somebody typed. `Registry::WorkflowRunner` passes the person who is signed in, and the app that acts for them. `continue_workflow_run` passes itself and the app that queued it, not the person
whose run it is, because it does not act as them. `revise` writes the slug of the earlier step: `refused` when it returns
`errors` or `_validation_errors`, and then its answer is not saved. Any other answer is saved and recorded as `stayed`, or
as `refused` when the step says so by `step_outcome` or `template_data.errors` alone.

A `moved` or `stayed` row is saved together with what the step gave, or neither is. A `refused` row is written after
that, and a `failed` row after the step's own transaction is gone. If either cannot be written, that is only logged: the
person still gets the refusal, and the caller the step's error, unchanged. Inside a transaction of the caller a failure
leaves no row, because the caller rolls back, and a `refused` row that cannot be written dies, because the database
takes nothing more there.

Not in the record:

- a form that no step got: one for a step that the run has passed and that cannot be answered again, or one that the controller refused itself;
- a refund for a payment that came too late (`settle_late_payment`), which is no step of the run;
- screens that are not workflows, and the page editor's preview, which saves nothing.

A step that has nothing to ask and is passed over does get a row. So does the start of a run, which processes the first
step. When nothing was sent with the start, a first step that misses its answers is recorded as `stayed`, because nobody
was refused anything (`process( ..., is_unanswered => 1 )`). A start that did send answers can be `refused`.

### Running a Step

`Registry::WorkflowRunner` runs steps for whoever asks on behalf of a person: it knows no request. Call these, and not
its smaller methods, because the order of what they do matters:

| Call | Does |
|---|---|
| `create_run( $workflow, { continuation_id } )`, then `begin( $run, { sent, is_form } )` | Starts a run. Between the two the caller notes whose run it is |
| `submit( $run, $step, \%answers, { page } )` | Gives the answers to the step, queues what has to follow, and passes over the steps that have nothing to ask |
| `revise( $run, $at, $slug, \%answers, { page } )` | Answers an earlier step again, if the step `$at`, where the run waits, allows it |

Two questions come first, and the caller asks them. **May this person run the workflow?** `may_start_workflow`, before
`create_run` and before any call for a run: the runner cannot tell whether it was asked. **Is it their run?** `find_run`,
or `may_act_on`: `begin`, `submit` and `revise` die for a run that this runner neither made nor admitted so.

`page` is the theme's page that the form came from, or undef. It has to be given: without it, answers that the page does
not show would be erased.

Each gives a `Registry::WorkflowRunner::Result`. `begin` and `submit` give a promise of one when the step answers with a
promise. Its `kind` follows the outcome above:

| `kind` | Means |
|---|---|
| `moved` | The answers are taken, and the run waits at `step`. When `$result->run->rests($db)` is true, that is a last page that only says what was done |
| `stayed` | Nothing is wrong, and the run stands where it stood |
| `refused` | Something is wrong. `errors` and `field_errors` say what, unless the step says it on its page only |
| `redirected` | The person has to go to `given->{redirect}` first |
| `finished` | The run is over. `parent` is the run that waited for it, with its workflow and step, or undef |
| `stopped` | An app acts for the person, and `step` is closed to it. That step was not processed, and `stop` says why. The answers to an open step before it are taken |

Look at `not_taken` first. When it is filled, no step got the answers and nothing has changed:

| `not_taken` | Why |
|---|---|
| `over` | The run is over |
| `another_choice` | It is a choice from the list that the run began with. Each choice begins a run of its own |
| `saved_before` | It is a form of a record from such a list, and that record is saved |
| `elsewhere` | The run waits at another step, and the one that was answered cannot be answered again. `revise` may still take the answers |

**When an app acts for the person**, the runner is made with its `client_id`. It then asks `Registry::MCP::Stops` before each
step, also before one that is passed over, and so does the job that it queues. Three things differ from the browser:

- It is stopped before a closed step.
- What goes wrong after the answers were saved is told and is no error. `not_passed` is `{ step, errors }` when a step that
  was passed over refused, or died, which the log explains. `kind` is then what came of the answers.
- When only the last page is left, the runner submits it, and the run is `finished`. In the browser it stays on that page.

`WorkflowRun->unfinished_for( $db, $person_id, $limit )` finds the runs that a person can go on with, wherever they were begun.

### What the connector may do

An app such as Claude works on runs through five tools at `/mcp`, in `Registry::MCP::Workflows`. It acts as the person who
allowed it, goes through the same runner as the browser, and may do less than that person:

| Tool | Does | Needs |
|---|---|---|
| `list_workflows`, `read_page`, `run_status` | Say which tasks there are, what a page shows, and where a run stands | `registry:read registry:pages` |
| `start_run`, `submit_step` | Start a run, and give answers to the step at which it waits | also `registry:write`, which only an admin can give and which is worth nothing once they are no admin |

- `may_start_workflow` is asked on every call, so a right that is taken away ends at once.
- The run stops before a step that is closed, for one of the five reasons [below](#what-the-claude-connector-may-do-with-a-step):
  `money`, `access`, `agreement`, `people` and `not yet`. The app gets the reason and a link. The person goes on in the
  browser, and the app from there.
- A step whose page is longer than an answer holds (`Registry::MCP::PageText->part`) is left to the person too: nobody
  can agree here to what the app was not shown. No class is excepted.
- The app names fields, never hidden values. What it leaves out keeps the value that the page has.

**An answer is taken once.** Each step comes with its `state`, which is how often a step of this run was processed.
`submit_step` sends it back, and answers to another step or an older state are not submitted: the app is told where the run
stands now. So answers that are sent again, because the answer to them was lost, change nothing once the row of the step is
saved. For the time of one call the run is locked too (`WorkflowRun->alone`), and a second call of `submit_step` at that
moment is told to ask `run_status` first.

**What can still be done twice:**

- *A start.* `start_run` sent twice makes two runs. Its description says to ask `run_status` first.
- *An option that starts a task.* Sent again, it gives the run that it started, but only while nobody has answered that one.
  Afterwards it starts another.
- *A step whose work was stored, when the connection was lost before the row was saved.* `WorkflowRun->process` saves the row
  after the step has done its work, so the run still waits at the step. This is so in the browser too.

**What the lock does not shut out.** It is between calls of `submit_step`. A browser and a job do not take it:

- *A browser and an app.* The app looks at `state` once more just before it submits. What is left is the time of the step
  itself: both may then be processed, but only the first moves the run on. The data of both is merged.
- *Two tabs of a browser* have no `state`. A form for a step that the run has left is not taken, but two of the same step at
  the same moment are both processed.
- *A job* that drives a run has a lock of its own, which keeps out other drivers only.

So a step that must not do something twice has to see to it itself, as those that charge money or publish do.

**The last page.** In the browser a run stays on a page that only says what was done, until its button is pressed. For an app
the runner closes such a run, because nobody is there to press it: the app gets the text of the page, `finished`, the tasks
that may follow, and where the run stands that waited for this one.

### Going back to an earlier step

Somebody who uses the Back button, or a link in the progress bar, and sends an earlier step again gets one of these:

- **The answer counts** when that step, and each one after it up to where the run waits, only keeps its answers in the run.
  The run goes on from there, through the steps after it, which show what was answered before. A class says so with
  `method only_keeps_answers () { 1 }`, and a plain step needs not say it. Its page has to show what was answered before. Do not say it for a step that makes, holds or charges for something.
- **The step where the run waits revises it** (`revises`). The answer is saved, and the run stays where it is.
- **Nothing is changed**, and the page says so. A form that comes within ten seconds of the last one for that step is taken
  for a double click, and nothing is said.

An app cannot go back. It is told whether the person can, with the link.

### Step Navigation

Workflow steps are connected in a linear sequence using the `depends_on` field. The workflow system provides methods to:

- Get the first step of a workflow
- Get the next step after a given step
- Get the last step of a workflow

When a run finishes, a continuation still redirects to its parent run. A run
with no continuation redirects (302) to the person's home (`home_url`), or to
`/` when they have no home the run gate admits or nobody is signed in. An HTMX
post is answered with `HX-Redirect` to the same place instead, since HTMX would
follow a 302 and swap the whole home into the form's target. Posting to a run
that already finished answers the same way and changes nothing. The target is
never read from the request (a `Referer`, `HX-Current-URL` or form field), and a
finished run never answers `201 DONE`.

### Runs no person is waiting on

Some steps happen after the person has left: a refund settling, the second half
of a change, a move Stripe reports, an expiry. The Minion task
`continue_workflow_run` (`lib/Registry/Job/ContinueWorkflowRun.pm`) drives those.
It takes `{ tenant => <schema slug>, run_id => <uuid> }`, connects to that
tenant's schema, and processes the run's next step, then the next, from
`latest_step_id`, until the run completes or a step needs a person. With
`client_id` among the arguments an app queued it, and a step that is closed to
apps needs a person too. Such a job never keeps one from being queued for
anybody else, and gives way to it while it waits. A step's
result and the advance of `latest_step_id` are written in one statement, so a
step whose result was persisted is never run again.

Only one driver works on a run at a time. The job takes a Postgres advisory lock
keyed by the run id; a second job for the same run waits for it, then finds the
run where the first left it.

When a step dies, the job records on the run, under the server-owned key
`__driver`, `{ step, attempt, error, at }`, and fails, and Minion retries it
(queue it with `Registry::Job::ContinueWorkflowRun->enqueue`: ten attempts, and one job waiting per run). The last failed attempt also records
`state => 'halted'`. A drive that ends without dying clears `__driver`. Clients
cannot write `__driver`: `Registry::WorkflowRunner` strips it from every form.

**A half-finished run** is one parked at `latest_step_id` with
`__driver.state = 'halted'`. Every step up to and including `latest_step_id` has
fully happened; the step named in `__driver.step` (the next one) and every step
after it has not been persisted. If that step moves money, its call may have
reached Stripe before the job died: Stripe is the truth. The webhook Stripe sends
for it, or re-running the step, settles it, because a money-moving step sends
Stripe an idempotency key derived from state it saved before the call (the
payment row it links to the run, as `pi-create:<token>`; `refund:capacity:...`
for a capacity refund), and Stripe answers a repeated key with its first answer
rather than moving the money again.

To resume a halted run, an admin fixes what `__driver.error` names, then
enqueues `continue_workflow_run` again with the same arguments. The driver
starts at the halted step, not the first one.

A step with `stopped_alert` words the alert of its halt itself. `CompleteChange` does: its alert leads an admin to
`/entitlement-decision?change=<run id>`, where they have it tried again or say that they made the refund by hand
(`Registry::DAO::UnfinishedChange`).

The `attendance_check` sweep (`lib/Registry/Job/AttendanceCheck.pm`) uses the
same driver in-process: each check starts an `attendance-check` run in the
registry schema and drives it to the end. The driver returns where the run
stopped and leaves finishing the Minion job to its caller, so the sweep finishes
with the tenants it covered. The sweep's next run is queued by
`Registry::Job::Recurring`, never from run data. A check gets one attempt, so a
step that dies halts that run and alerts registry's admins at once.

A workflow whose runs only a job or endpoint starts is **background**: its first
step's metadata has `background: true`. `attendance-check` and
`entitlement-stripe-move` are both. A background workflow answers 404 at
`/<slug>`, at every step URL and as a callcc target, to every visitor, and
creates no run (the gate's reason `background`, in `may_start_workflow`). Its job
or endpoint calls `new_run` directly, so it is unaffected. Only the JSON `true`
counts: `background: false`, the string `"true"` or no key leaves the workflow
reachable. The `background-workflows` migration set the flag on the stored rows
of both in every schema; the YAML carries it for new ones.

## Advanced Features

### Continuations

Continuations are a powerful feature that allows one workflow to start another workflow while passing contextual data between them. This enables:

1. Breaking complex processes into smaller, reusable workflows
2. Creating workflow libraries that can be composed together
3. Allowing different user roles to participate in a connected process

When a workflow run has a continuation, it sets the `continuation_id` field to reference another workflow run. Specialized workflow steps can check for continuations and update them with data processed in the current workflow.

Example of continuation logic in a specialized step:

```perl
method process ( $db, $ ) {
    my ($workflow) = $self->workflow($db);
    my $run        = $workflow->latest_run($db);
    my %data       = $run->data->%{ 'name', 'metadata', 'notes' };
    my $project    = Registry::DAO::Project->create( $db, \%data );

    # Update the current run with the project ID
    $run->update_data( $db, { projects => [ $project->id ] } );

    # If this workflow is a continuation of another, update that one too
    if ( $run->has_continuation ) {
        my ($continuation) = $run->continuation($db);
        my $projects = $continuation->data->{projects} // [];
        push $projects->@*, $project->id;
        $continuation->update_data( $db, { projects => $projects } );
    }

    return { project => $project->id };
}
```

### Workflow Composition

In Registry, workflows can be composed by using specialized workflow steps that initiate new workflows. This pattern allows for:

1. Modularity - Building complex processes from simpler components
2. Reusability - Common workflows can be reused across different processes
3. Role separation - Different workflows can be assigned to different user roles

Who may reach a workflow directly is its stored roles or public mark; see "Who may run a workflow" above.

Example of a specialized workflow step that initiates another workflow:

```perl
class Registry::DAO::InitiateProjectWorkflow :isa(Registry::DAO::WorkflowStep) {

    method process ( $db, $ ) {
        my ($workflow) = $self->workflow($db);
        my $run        = $workflow->latest_run($db);

        # Find the program creation workflow
        my $project_workflow = Registry::DAO::Workflow->find(
            $db, { slug => 'program-creation' }
        );

        # Create a new run of that workflow
        my $project_run = $project_workflow->new_run(
            $db, { continuation_id => $run->id }
        );

        # Return reference to the new workflow run
        return { project_workflow_run => $project_run->id };
    }
}
```

### Multi-tenant Support

For the operator's task guide (gaining a workflow, the 403 checklist, running the divergence report and its rulings), see [How Tenants Gain and Run Workflows](../guides/workflow-entitlements.md).

A tenant runs its own copy of a platform workflow, in its own schema. The copy arrives when the tenant accepts the platform's offer that grants the workflow's run right (`run:<slug>`): `Registry::DAO::Tenant->accept_platform_offer`, which tenant signup's accept step (`TenantPayment`, through `provision`) calls. Never a CLI or a migration. Accepting copies each workflow the offer version grants, from `registry` only, into the accepting tenant's schema only; submitted data naming another tenant or schema is ignored. The copy brings the workflow's steps with their classes, the outcome definitions its steps use, and its role data (`roles` or the `public` mark). The accept and the copies are one transaction: a copy that fails leaves no entitlement and no partial workflow.

A tenant that already holds a copy of the slug:

- keeps it when it is the same as the platform's, by the divergence comparison below, so there is still one copy;
- has it replaced by the platform's definition only under a `Ruling: replace <tenant>/<slug>` line in `docs/reviews/tenant-workflow-divergence.md`, perigrin's recorded rulings;
- otherwise keeps it: under a `Ruling: merge <tenant>/<slug>` line, which needs a hand merge, or with no ruling. The accept's result names each kept copy, why, and its differences.

So a new tenant's workflows are exactly those its accepted offer's entitlements grant. Provisioning copies no others: it no longer copies every `registry` workflow, nor skips `tenant-signup` and `registry-storefront` by slug. No offer grants those two, or the platform's screens (`platform-tenants`, `platform-revenue`, `platform-usage`, `platform-runbook`, `platform-settings`) and its home (`platform-dashboard`), to a tenant, and the accept never copies a workflow `Registry::WorkflowDivergence::never_copied` names even if one did. A tenant provisioned without accepting an offer holds no workflows. Migrations that reset a workflow change only `registry`'s copy, so a tenant's copy can fall behind or be edited away from the platform's. To see how, run:

```bash
carton exec ./registry workflow divergence registry
```

It compares every tenant schema in `registry.tenants` with `registry`, and is read-only: it only runs `SELECT`s. For each tenant it reports:

- a slug the tenant has that `registry` does not, and a `registry` slug the tenant lacks. `tenant-signup`, `registry-storefront`, the `platform-*` screens and `platform-dashboard` are never copied to a tenant, so their absence is expected and not reported; a tenant that does hold one is reported;
- for a shared slug, the step order (the `first_step`/`depends_on` walk) and its roles and public mark, and for each shared step its `class`. Its description and its metadata, such as a home's menu, are not compared.

Every difference names the field and both values. `registry` itself is never a section, and a tenant whose schema is missing or unreadable gets an error line while the others are still compared. The output is Markdown, one section per tenant in slug order, and is what `docs/reviews/tenant-workflow-divergence.md` records.

### Pages, homes and menus

For the operator's and tenant admin's task guide (showing and setting a home with `registry home`, why a menu entry is missing, the brand page, and where each old address now goes), see [Pages, Homes, Menus and Brand](../guides/tenant-navigation-and-brand.md). The rulings are [ADR 008](../decisions/008-tenant-driven-navigation-and-brand.md) and its amendment.

A tenant's navigation is built from its own workflow rows; there are no navigation tables and no tenant kinds in code.

- **Page or task.** A workflow with a `<slug>/index` template is a page: `Workflows#index` renders that landing page from the first step's `landing_data` (told the requester) and starts no run. A workflow without one is a task: `GET /<slug>` finds or creates a run. A first step whose class says `page_only` (`Home`, `PlatformPage`, `PageEditor`) refuses a `POST /<slug>` with 405. It does so without an `index` page too: then a `GET /<slug>` still starts a run, and forms post to the run's own address.
- **A step that never completes.** The page editor (`Registry::DAO::WorkflowSteps::PageEditor`) is a workflow of one step whose every answer has `stay`, so its run goes on for as long as the person is signed in. The run holds nothing of what is edited. Its screens have addresses: a `GET` with a query, such as `/page-editor?page=<name>&view=history`, is answered from the query alone (`prepare_template_data`), so each can be linked, loaded again and opened in a second tab. Only a form changes anything. The step answers a save with a promise, so it is `page_only`: a `POST` to `/page-editor` would start a run and drop that promise.
- **Home.** A home is a workflow whose first step's `metadata` has `home_for` (a list of roles), an optional integer `home_rank` and an optional `menu` of `{ slug, label, group? }` entries. `Registry::DAO::Workflow->homes_for_role` lists the request tenant's homes for a role, by rank then slug; the `home_for` helper takes the first that `may_start_workflow` admits, and `home_url` is its address (`/` for the storefront, or with no home). Sign-in, the shell's brand link, the 403 page and a run that completes with no continuation all go there.
- **Menu.** The `home_menu` helper reads the home's `menu` on every request and keeps only the well-formed entries whose slug `may_start_workflow` admits; `layouts/_menu` renders each as a plain link to `/<slug>`, grouped. Configuration can arrange and hide, never grant.
- **Writing a home.** `Workflow->validate_home` holds every home, shipped or set, to that shape and to slugs that exist in the schema; `Workflow->set_home` writes the three keys onto the first step in one statement. The operator's `registry home show|set` command calls them. A home with no step class of its own uses `Registry::DAO::WorkflowSteps::Home`, whose `landing_data` is the menu.
- **Panels.** Any page requested with `HX-Request` (not boosted, not a history restore) renders without its layout, whether it uses `% layout` or `% extends`. A home embeds other pages and fragment routes as `data-home-panel` elements with `hx-get`; pages no menu lists are reached that way, and `t/security/every-page-is-reached.t` fails on a page no home reaches.
- **Authority in the page.** A page whose authority is not the tenant's declares `% page_requires('<guard>')` on its template's first line, mirrored in `Registry::Guard::%PAGE_AUTHORITY`; the renderer and `may_start_workflow` (reason `authority`) both ask it, whatever row the tenant holds under that slug. The renderer asks whichever handler serves the page: register a new template handler with `$app->add_page_handler( $name => $code )`, never with the renderer's own `add_handler`, or it would skip the check.

## YAML Examples

### Basic Workflow

```yaml
name: Teacher Onboarding
description: Collect a teacher's details and create the account
slug: teacher-onboarding

steps:
  - slug: teacher-details
    description: Enter the teacher's details

  - slug: create-teacher
    description: Create the teacher's account
    class: Registry::DAO::WorkflowSteps::CreateUser
```

### Workflow With Continuations

```yaml
name: Session Creation
description: Create a new session with multiple events
slug: session-creation

steps:
  - slug: session-details
    description: Enter basic session information

  - slug: create-events
    description: Start event creation workflow
    class: Registry::DAO::WorkflowSteps::InitiateEventWorkflow  # illustrative: would need a shipped file

  - slug: review-events
    description: Review created events

  - slug: create-session
    description: Create the session with events
    class: Registry::DAO::WorkflowSteps::CreateSession
```

### Specialized Workflow Step

```yaml
name: User Creation
description: Create a new user account
slug: user-creation

steps:
  - slug: user-details
    description: Enter user information

  - slug: create-user
    description: Create the user account
    class: Registry::DAO::WorkflowSteps::CreateUser

  - slug: confirmation
    description: Confirm user creation
```

## Implementation

The Perl codebase implements workflows using the following classes:

- `Registry::DAO::Workflow` - Manages workflow definitions and execution
- `Registry::DAO::WorkflowStep` - Base class for all workflow steps
- `Registry::DAO::WorkflowRun` - Tracks workflow execution and data
- Specialized step classes (e.g., `Registry::DAO::WorkflowSteps::CreateUser`) - Implement custom logic
- `Registry::WorkflowRunner` - Runs a step for every caller (see [Running a Step](#running-a-step))
- `Registry::WorkflowScreen` - Says what a page is given
- `Registry::Controller::Workflows` - The browser's caller. It keeps the session, the flash, HTMX and the redirects

A new caller goes through the runner and the screen, so that no check is missing and the page is the one a person
would see. The functions of `Registry::WorkflowScreen` take the controller:

| Function | Gives |
|---|---|
| `of_step( $c, $runner, $run, $step, %opt )` | A hash of arguments for `render`, for the page of the step. It is undef when the step has nothing for what was asked, such as an unknown section. `%opt` may have `errors`, `params`, `template_data` and `also` |
| `of_landing( $c, $workflow, $first_step, %opt )` | The same for the page `<slug>/index`, which is shown before there is a run, or a `Registry::Refusal`. `%opt` may have `params`, in place of what the request has |
| `has_landing( $c, $slug )` | Whether the workflow has a page `<slug>/index` |
| `progress( $c, $run, $step )` | Where the step stands in its workflow, for the progress bar |
| `step_name( $slug )` | A slug as a name |

None of them writes anything itself, but `of_step` has the step prepare its page, and a step may write then. The queue of
`entitlement-decision` marks the requests moot whose booking has ended, and names the runs that waited for them once, in
`resume_run_ids`. So a caller must ask the runner for `page_data`, give it to `of_step` as `template_data`, and call the
runner's `drive_waiting` with the same data, or those runs wait for ever. A caller that must change nothing gives a
database handle that cannot write.

The Claude connector is such a caller. `Registry::Controller::Connector->page_html( $workflow, \%filters )` gives the
HTML of a page in `%PAGE` of `lib/Registry/MCP/Stops.pm`, as the person of the token sees it. It gives undef when they may
not see it or the page is closed. There is no run: `Registry::DAO::WorkflowRun->unsaved` is in no table, and `update_data`
on it dies. While the page is written every handle from `$c->dao` only reads, so a step that writes dies. The
page finds the filters in the address, and nothing else of the request and nothing of a session. `written` does the same for
any page.

**The read-only handle is a safeguard, and no reason to open a step.** It covers `$c->dao`, further connections of its
pool (`$db->pg->db`) and what `connect_schema` gives. It does not cover:

- `$c->app->dao` and `Registry::DAO->new`, which give a handle that writes
- `$c->minion->enqueue`, because the queue of jobs has a connection of its own
- `pg_notify`, which PostgreSQL allows in a transaction that only reads
- code that switches it off with `SET`
- what is outside the database, such as mail, Stripe and files

So read what a step does while it prepares its page, before you say `CONNECTOR => 'open'`.

## Development Guidelines

When developing new workflows:

1. Consider breaking complex workflows into smaller, reusable components
2. Use continuations to connect related workflows
3. Create specialized workflow step classes for complex business logic
4. Ensure workflow steps have clear, descriptive names and slugs
5. Document the purpose and requirements of each workflow
6. Test workflows thoroughly, especially those with continuation
7. State in each new step class what it is to the Claude connector, with `CONNECTOR` (below)

### What the Claude connector may do with a step

A step is closed to the connector until its class says otherwise. The class states it on its first line:

```perl
class Registry::DAO::WorkflowSteps::OfferPrice :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'open';
```

It is `'open'` or the reason why the step is closed:

| Reason | The step |
|---|---|
| `money` | charges or refunds, or decides or asks for it |
| `access` | gives somebody an account |
| `agreement` | takes agreement to terms |
| `people` | shows or takes details of children, families or account holders |
| `not yet` | nobody has judged, or its part of the connector is not built |

- A run stops before a closed step in the same way for each reason: the app gets the reason and a link, and nothing of the page.
- **Where two reasons apply**, state `people` before `money`, `access` and `agreement`, so that the app says that families are shown there.
- Judge what the class does, and what the engine or a job runs after it. When in doubt, leave it closed.
- A page that shows children, parents or payers is `people` until its templates hold them in `private_details` (below).
- `user-creation/info` is open although the new person may be a parent or student: whoever asks gives the name and address themselves, the page shows only what this run was given, and the step that makes the account is closed.
- What a class inherits does not count. One that extends an open class is closed until it states `CONNECTOR` itself, and an empty `CONNECTOR` is `not yet`.
- A step of the plain base class cannot say what it is for. `%BASE_STEP` in `lib/Registry/MCP/Stops.pm` does, by workflow and step.
- Only shipped workflows are open. One that a tenant or the platform's admin built is `not yet`, whatever its classes say, and nothing in a database row can open a step.
- Add the step to the table in `t/security/connector-stops.t`. That test also searches open classes for words that reach money, accounts, roles, terms or people, and asks for a reason where it finds some. It cannot see what a called DAO does, so it does not replace reading the class.
- A new workflow whose first step is open needs answers in `t/lib/Test/Registry/Walks.pm`. `t/e2e/connector-walks-every-workflow.t` carries out every task there through `/mcp`, and fails for one that has none. It also looks for fields without a label, radio buttons without a legend, and answers that are lost when nothing is submitted.

### What the Claude connector may not read on a page

No detail of a child, a family or a payer may reach the connector. In a template, what shows one goes into a block:

```perl
<td>
    %= private_details begin
    <%= $payment->{payer_name} %>
    % end
</td>
```

On the screens the block is as if it were not there. In a page for the connector it is not run, and
`<span data-private></span>` stands in its place, so nothing in it is computed or written.

- Hold the whole entry, such as the `li` of a child in a waitlist, and not only the name. Titles and counts stay outside.
- Text in an attribute counts too, such as `title`, `aria-label`, `value`, `data-*` or a `mailto:` link. So does the title of the page: never put a person into `title`.
- Hold a control that shows a person as a whole, inside its form and with its label: never one `option` or one radio alone, and never a control that names its form with `form=` from outside. The reader then sees that the form is incomplete and leaves it to the browser.
- A platform web component uses the same block, or [says that all of it is private](pages.md#writing-a-platform-web-component).
- An error of Perl or of the database is no text for a page, because it has a file, a line or a query in it. Say in words what is wrong, and log the error.
- `t/controller/mcp-read-page.t` reads every open page and step with a child, a parent and a payer whose names are unmistakable. If your page shows people from another table, add them to its `seed_family`.

The street of a location is left out too, because it may be somebody's home. The connector gets the name and the city of a
location, and the street only in the form of the location that is being edited, where it is the value of a field. Where a page
shows an address as text, use `location_address`, with the whole address and a hash that has `city` and `state`:

```perl
<%= location_address $location->address_line( $location->address_info ), $location->address_info %>
```

On the screens it gives the whole address, and in a page for the connector city and state, or nothing when there are none.

- Use `location_address` for the address of a location, above all inside a form. It leaves no mark, so the form can still be answered.
- Use `private_details` for people. A form with its mark in it is withheld from the connector, because what it would send might be incomplete.
- `t/security/connector-street-address.t` reads the steps of `location-management` and `program-location-assignment`. Add yours when it shows an address.

`registry.for_connector` in the stash tells both helpers. `Registry::Controller::Connector` alone sets it, while it writes a page.
