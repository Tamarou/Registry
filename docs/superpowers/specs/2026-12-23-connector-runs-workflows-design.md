# The Claude connector reads and runs workflows: design

Status: draft for perigrin's approval, 2026-12-23. Issue: #576 (which absorbed #562).

Base commit: `main` at a7c7395a.

**Built after `2026-12-23-markdown-pages-design.md`** (branch `markdown-pages`),
called "the pages design" here. perigrin, 2026-12-23: "the 576 design needs the
template work as a pre-condition". This design assumes it is finished: pages are
Markdown, no template is run from the database, and workflows tenants build have
pages of their own. Check the claims below about today's code again before
planning, because that work changes much of it.

Extends `2026-11-25-claude-connector-design.md`, called "the connector design"
here. Where the two disagree, this one wins; see "What this changes in the
connector design".

## Intent

perigrin, 2026-12-23: "It's entirely so running a tenant, including the
platform, can happen in conversation."

Everything a tenant can do is already a workflow. Claude should be able to use
any of them, as the signed-in person, under the rules the screens apply. No one
should have to write a tool for each job.

## Goals

- An admin can run their tenant's day-to-day work by talking to Claude: set up
  programs, classes, sessions, locations and offers, and read their pages.
- The platform's admin can do the same for the platform: read the tenants,
  revenue, usage, runbook and settings pages, and create a tenant.
- A workflow added or customised later works with no connector change, including
  one a tenant builds.
- An admin can edit their tenant's pages by talking to Claude, through the page
  editor and under its checks.
- A person can see afterwards what was done, when, by whom and through which app.

## Non-goals

- **Moving money.** Claude takes no payment and sends no refund. It goes as far
  as the step before, then gives a link.
- **Parents and students.** Only admins and staff can connect, as now.
- **Children's and families' details.** The connector design keeps these off
  until there is a separate decision about fields, roles and logging. This
  design keeps them off. Staff names and emails are allowed: setting up a class
  means choosing who teaches it.
- **Replacing the ten existing read tools.** They return exact figures and stay
  as they are.
- **Markdown output for those tools.** That is #563.

## Anti-goals

Any of these makes the feature a failure, even if it works:

- Claude does something the person could not do on the screens.
- A change happens that skips a check the screens apply.
- Claude moves money, or agrees to legal terms on anyone's behalf.
- A child's or family's details reach the model through a page nobody thought about.
- Claude can change code that runs on the server, or handles a password.
- A platform-only path appears. The platform is a tenant.

## Approaches

How should Claude learn what a step asks? Steps validate their answers but do
not declare their questions. Field names, labels and choices are only in the
page's form.

1. **Read the form (chosen by perigrin, 2026-12-23).** Registry renders the
   step for the person, then gives Claude its text, fields and choices. It
   covers nearly every workflow at once, including ones tenants write or
   customise, and cannot drift from the screens. It cannot see what a form
   builds with JavaScript, and it is only as clear as the labels.
2. **Declare every step's fields by hand.** The most precise. About 100 steps
   would each be described twice, and tenants' own workflows would get nothing.
3. **A tool for each job.** The smoothest for the few jobs covered, but it is
   the hand-written list this replaces.

Approach 2 is used only for steps whose form is not enough (see "Forms that
need help").

**Evidence for 1.** A scan of every shipped step template on 2026-12-23 found
one visible field without a label, on `admin-dashboard`. Few steps depend on a
script: `workflow-creation/info`, `tenant-signup/users`, two in
`program-location-assignment`, and the payment steps, which are off limits
anyway.

## The five tools

All five are generic and the same for every tenant. None takes a tenant
argument: a token is one person in one tenant.

| Tool | Does | Scope |
|---|---|---|
| `list_workflows` | the workflows this person may use here: slug, name, description, whether each is a page, a task or both, and where it will stop | `registry:read` |
| `read_page` | a page workflow's text, with its filters as fields | `registry:read` |
| `run_status` | a run's workflow, current step, and that step's page and fields; with no run given, the person's unfinished runs | `registry:read` |
| `start_run` | starts a run and returns its first step, as `run_status` does | `registry:write` |
| `submit_step` | submits answers to the run's current step, and returns the next step, the refusal, or that the run is finished | `registry:write` |

A step comes back as structured data:

```json
{ "run": "7f7e…", "workflow": "offer-publishing", "step": "refund-policy",
  "position": "6 of 10", "text": "Refund policy. When a booking can be refunded…",
  "fields": [
    { "name": "refund", "label": "Refund", "type": "choice", "required": true,
      "choices": [ { "value": "none", "label": "None" },
                   { "value": "full_until_cutoff", "label": "Full refund until a cutoff" } ] },
    { "name": "cutoff_hours", "label": "Hours before the start", "type": "number" } ] }
```

### Reading a page

- The page is rendered as it would be for this person, by the same code the
  screen uses. Registry returns the text of its main content, keeping headings,
  lists and table rows. The shell, scripts and styles are left out.
- **What counts as a page:** a workflow with an `<slug>/index` template, such as
  the platform's screens and Payments, and a workflow with one step, such as
  `admin-dashboard` and `program-setup`.
- A one-step workflow's screen starts a run as it opens, which is metered.
  Reading it does the same, and reuses the person's unfinished run if there is
  one, as the screen does.
- **Panels.** Part of a page that loads by itself afterwards, such as each panel
  on the platform home, is not in the text. It is given as the name of the page
  it shows, which Claude can then read.
- **Private details are left out.** A platform web component marks an element that shows a
  child's or family's details, and the reader replaces it with "[hidden: a
  person's details]". The first uses are the payer's name and email on the
  platform runbook, and names on the admin dashboard's waitlist and
  notifications. Screens are unchanged.

### Reading a form

- Only the form that submits the step counts. A step with several forms, such
  as "choose one of these or create one", returns each as a named option.
- Labels, required marks, choices, limits and current values come from the form.
- Buttons with a name and value, such as `action=publish`, are a choice field.
- Hidden fields are never shown. `submit_step` fills them from the freshly
  rendered form.
- A file or password field makes the step browser-only. No shipped workflow has
  a password field once the add-user form loses its unused one (a separate pull
  request), so adding a member of staff works in conversation. This is a safeguard.

### Submitting

`submit_step` takes the run, the step's slug and an object of answers.

1. The person must be the one who started the run, and must pass the same gate
   as a browser request, checked again on every call.
2. The step named must be the one the run is waiting on. Otherwise nothing is
   submitted and the answer says where the run stands.
3. The form is rendered again. An answer for a field it does not have, or a
   value that is not one of its choices, is refused by name. This is stricter
   than the screens: a browser can post any field.
4. The answers go down the same path as a posted form, and the step validates
   them as always. Its errors come back as the refusal.

**Finishing.** On the screens most runs stop on a last page that only shows a
summary and is never submitted, so the engine never counts them as complete.
When a run reaches a last step that has no form and whose class does nothing when
submitted, the connector submits it, which completes the run and lets a hand-off
return to its parent. `run_status` leaves out runs resting on such a step, so
work finished in a browser is not listed as unfinished. The screens do not change.

`run_status` never returns the run's stored data. That holds more than answers,
such as the network address and details entered at a stopped step. A review step's
own page plays the answers back.

`callcc` hand-offs work as on the screens: the hand-off is an option on the
step, and the answer is then the other workflow's step.

## Who may do what

- **The run gate decides,** through `may_start_workflow`: role, plan, required
  holdings and page authority. The connector adds rules but never relaxes one.
- **`registry:write` is new, and for admins only.** The consent page says in
  plain words that the app can make changes, and offers read-only as a choice.
  Staff can only be given `registry:read`. The role is checked on each call, so
  an admin who becomes staff loses write at once.
- **Existing connections stay read-only** until the person reconnects.
- **Every workflow is open unless its steps say otherwise.** Being open grants
  nothing: the gate still applies.

## Where Claude stops

A step class can say the connector may not run it, and why. It is code, not
data, so a workflow a tenant writes from the same classes stops in the same
place. A step that uses the plain base class cannot carry a stop: it needs its
own class first, and a migration to put that class on stored rows, because
importing never updates an existing workflow.

| Reason | Effect | Steps |
|---|---|---|
| `money` | Claude can bring a run here, but not submit the step | every step that charges, refunds or approves a refund: the checkout and booking payment steps, a change's payment and completion, refund application, request approval, the platform fee refund exception |
| `people` | Claude cannot read or submit the step | steps that are about particular children, families or account holders: the day view, make-up booking, the list on the people page, the refund and change choosers, request approval; the answers people give to workflows a tenant built |
| `agreement` | Claude can bring a run here, but not submit the step | a step whose form takes agreement to terms from the person themselves |

The people page's stop covers its list only. Its "Add a user" task can be started
and run, because the person gives those details themselves.

At a stop, the tool returns the reason and a link to that step. The run belongs
to the person, so the link works once they are signed in. `list_workflows` says
in advance where each workflow will stop.

**Keeping the list honest.** A test finds every shipped step class whose code
can reach Stripe, a family member, an account holder or people's answers, and
fails unless the class declares a reason or is listed with why it needs none.
A second test plants a child and a payer with unmistakable names, reads every
page and step the connector allows, and fails if either name appears.

## Asking first

The `submit_step` description tells Claude to show the person the step's
answers and get a yes before calling it. It is marked `destructiveHint`, so
claude.ai also asks for permission.

Registry cannot prove the person saw anything. The connector design's two-step
`propose` and `apply_change` could not either, since Claude would make both
calls. This design relies on Claude asking, on the client's own prompt, on the
limits above, and on a record of what was done.

Page text can contain words typed by other people, such as a tenant's name. A
hostile one could try to instruct Claude. The limits above bound the damage: no
money, no lists of people, admins only, and a record of every step.

## The record

A new table, `workflow_run_steps`, in every schema: one row each time a step is
processed.

- **Kept:** run, step, person, time, how it ended (moved on, stayed, refused),
  and the OAuth client if it came through the connector.
- **Not kept:** the answers. They are in the run, and a second copy would need
  its own rules for children's data.
- Rows are only added. `WorkflowRun->process` writes them, so screens, the
  connector and jobs all leave the same trail.
- `/admin/connections` shows what each connected app has done, newest first.

## Creating a tenant

`tenant-signup` takes no payment: the new tenant accepts the revenue-share offer
and is created. Some of its rules assume a stranger in a browser.

- **Terms of Service.** The review step's "I agree" is for the person signing
  up. A platform admin creating a tenant for someone else must not agree for
  them. For that case the step does not ask, and the tenant awaits agreement:
  - Any admin of the new tenant can agree. They are asked when they first sign
    in, on a page that states the terms and the revenue-share rate together.
  - What is stored on the tenant: who agreed, when, and the terms version.
    Ordinary signup stores the same from now on; today it stores nothing.
  - Until then the tenant's admin screens and its connector are closed. So
    nothing can be published or sold, and the storefront stays empty.
  - The offer itself is accepted at creation, as now, because it is what grants
    the tenant its workflows. **perigrin to confirm** (see Open question).
- **Signup limits** exist to stop anonymous abuse: one tenant per internet
  address per day, and ten a day for the whole platform with a waitlist. Neither
  applies to a signed-in platform admin, and a tenant they create uses none of
  the day's places.
- **Telling the new admin.** Registry sends no email. The finished run gives the
  tenant's address, and the platform admin passes it on. The new admin signs in
  there with a magic link.
- **The new tenant's admin is always stated.** The person running the workflow
  is never the default.

Two pieces of tidying come with this:

- `TenantPayment` is renamed `CreateTenant`. It has charged nothing since signup
  stopped taking a card. The old name keeps working for stored rows until a later release.
- The review step's own checks move out of the web controller and into the step,
  so every caller gets them.

PR #565 changes the same page's agreement wording. Whichever lands second is
adjusted; neither depends on the other.

## Forms that need help

A step class can describe its fields itself, which replaces what the form says.
The first two use the plain base class today, so each gets its own class and a
migration, as above:

- `workflow-creation/info`: "Add another step" is built by a script, so the
  class describes a list of steps.
- `tenant-signup/users`: the same, for team members.
- `program-location-assignment/choose-locations` and `configure-location`: check
  whether the plain form is enough, and describe them if it is not.

## How it is built

- **One place runs a step.** Starting a run, checking who owns it, stripping
  fields only the server may set, processing a step, and queueing follow-up work
  all live in `Registry::Controller::Workflows` today. They move into a class
  both the web controller and the connector call. A second copy would drift, and
  the missed check would be a security bug.
- **Rendering** uses the same templates and data as the screen, including a
  tenant's own edited copies.
- **Limits.** Page text is cut at a fixed length, and says so when it is. The
  existing rate limit applies.
- **Metering.** Runs are metered as runs, as today. Calls to these tools are
  also metered as `connector_tool_calls`, like the existing ones.

## Order of work

Each is a pull request that stands on its own.

1. **The record:** `workflow_run_steps`, written by the engine.
2. **One place runs a step:** the move out of the controller, with no change in
   behaviour.
3. **Reading:** `list_workflows` and `read_page`, with the stops and their test.
   The platform's pages, and a tenant's
   dashboard and Payments page, work in conversation from here.
4. **Running:** `registry:write`, consent, `start_run`, `run_status`,
   `submit_step`, and what each app did on `/admin/connections`.
5. **Creating a tenant,** and the forms that need help.

## Testing

- **Every shipped workflow is walked through the connector** as an admin, to its
  end or its declared stop. A new workflow is covered by being shipped.
- **Every shipped step's form reads cleanly:** each visible field has a name and
  a label, or its class describes it.
- **Refusals:** another person's run, another tenant's run, a workflow the gate
  refuses, a read-only token, staff, an unknown field, a value that is not a
  choice, a stale step, and each kind of stop.
- **No money:** the walk uses a Stripe key that would fail if it were called.
- **Real templates and database**, as the project requires. No mocks of
  Registry's own code.
- **Page previews:** read through the connector as every role, they show no real
  person.
- **By hand:** perigrin creates a tenant and publishes an offer from claude.ai.

## What this changes in the connector design

| It said | Now |
|---|---|
| Phase 2 has `propose_*` and `apply_change` tools for each kind of change | five generic tools over workflows |
| Operator tools (the fleet, revenue, the runbook) need their own design | they are the platform tenant's pages, read like any tenant's |
| Applied changes are logged with the tool, preview and result | every processed step is recorded, whoever ran it |
| No refunds or money movement; admins only for writes; no rosters | unchanged |

## Open question

**May a platform admin accept the revenue-share offer for a new tenant before
anyone there has agreed?** The design says yes: the offer is accepted at
creation, nothing can be sold until the tenant's own admin agrees to the terms
and the rate, and an admin who does not agree has lost nothing. The alternative
is to create the tenant with no offer and accept it at first sign-in, which means
a tenant can exist with no workflows, a state nothing handles today.

## Left to the builder

- The names of the new classes and of the method a step uses to state a stop.
- The text limit for a page, and how tables are laid out as text.
- The wording of tool descriptions and the consent page.
- How the "awaiting agreement" page looks.
- How a platform web component marks a private element.
