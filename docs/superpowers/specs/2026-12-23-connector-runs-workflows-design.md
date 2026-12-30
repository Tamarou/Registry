# The Claude connector reads and runs workflows: design

Status: approved by perigrin, 2026-12-28. Issue: #576 (which absorbed #562).

Checked against `main` at 4e94257f.

**Built beside the pages work, not after it.** perigrin, 2026-12-23: "the 576
design needs the template work as a pre-condition". What made it one is done:
no template runs from the database, and pages have a format that is not code.
perigrin, 2026-12-27, asked for both in parallel. Three parts still wait for
`2026-12-23-markdown-pages-design.md`, called "the pages design" here:

| Part | Waits for |
|---|---|
| editing pages in conversation | the preview |
| the same for tenants | the tenants' page editor |
| workflows tenants build | their pages: today opening one is an error |

Extends `2026-11-25-claude-connector-design.md`, called "the connector design"
here. Where the two disagree, this one wins; see "What this changes in the
connector design".

## Intent

perigrin, 2026-12-23: "It's entirely so running a tenant, including the
platform, can happen in conversation."

Most of what a tenant does is already a workflow. Claude should be able to use
them as the signed-in person, under the rules the screens apply. No one should
have to write a tool for each job.

## Goals

- An admin can run their tenant's day-to-day work by talking to Claude: set up
  programs, classes, sessions, locations and offers, and read their pages.
  Where money moves, someone gets access or terms are agreed to, they press the
  last button themselves.
- The platform's admin can do the same for the platform: read the tenants,
  revenue, usage, runbook and settings pages, and create a tenant.
- A workflow added later needs no new tool: its steps say what Claude may do.
  Once tenants can build workflows, the same holds for theirs.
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
- **What is not a workflow yet.** Roles and deactivation, brand, domains,
  platform settings, attendance, bulk messages, and publishing a program from
  the dashboard are ordinary screens. Claude cannot use them, and says where to
  find them. Each comes within reach when it becomes a workflow.
- **Replacing the ten existing read tools.** They return exact figures and stay
  as they are.
- **Markdown output for those tools.** That is #563.

## Anti-goals

Any of these makes the feature a failure, even if it works:

- Claude does something the person could not do on the screens.
- A change happens that skips a check the screens apply.
- Claude moves money, or agrees to legal terms on anyone's behalf.
- A child's or family's details reach the model through a page nobody thought about.
- Text that a stranger typed, such as a tenant's name, leads Claude to give
  someone access.
- Something the person typed earlier is lost because Claude did not send it back.
- Claude can change code that runs on the server.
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

**Evidence for 1.** Nearly every step an admin can open was rendered and read
this way on 2026-12-27, and reads well. One field has no label, the date filter
on `admin-dashboard`. Three groups of radio buttons have their question only in a
heading. Two forms are built by a script: `workflow-creation/info` and
`tenant-signup/users`.

## The five tools

All five are generic and the same for every tenant. None takes a tenant
argument: a token is one person in one tenant.

| Tool | Does | Scope |
|---|---|---|
| `list_workflows` | the workflows this person may use here: slug, name, description, whether each is a page, a task or both, and where it will stop | `registry:pages` |
| `read_page` | a page workflow's text, with its filters as fields | `registry:pages` |
| `run_status` | a run's workflow, current step, and that step's page and fields; with no run given, the person's unfinished runs | `registry:pages` |
| `start_run` | starts a run and returns its first step, as `run_status` does | `registry:write` |
| `submit_step` | submits answers to the run's current step, and returns the next step, the refusal, or that the run is finished | `registry:write` |

A step comes back as structured data:

```json
{ "run": "7f7e…", "workflow": "offer-publishing", "step": "refund-policy",
  "state": 5, "position": "6 of 10", "text": "Refund policy. When a booking can be refunded…",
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
- **Reading changes nothing.** On the screens, opening a one-step workflow starts
  a run, which is metered, and opening `entitlement-decision` closes old requests.
  `read_page` starts no run and does none of this; a page that cannot be shown
  without it stays closed to Claude.
- **Filters and links.** A page's filters are fields of `read_page`, and only
  those the page itself offers.
- **Panels.** Part of a page that loads by itself afterwards, such as each panel
  on the platform home, is not in the text. It is given as the name of the page
  it shows, if that page is a workflow. The panels on `admin-dashboard` are not,
  and are left out with a note.
- **Private details are never written.** A template puts what shows a child's or
  family's details, or a payer's, into a helper. When a page is written for
  Claude, the helper does not run what it holds and leaves an empty element, for
  which the text says "[hidden: a person's details]". So the words are not in the
  HTML that is read, and nothing has to be taken out of it. Only the connector's
  own code can ask for a page so, and no request can. The first uses are the payer
  on the platform runbook, and on the admin dashboard the waitlist, the approval
  requests and all of the notifications, whose text can name a child. A platform
  web component does the same. Screens are unchanged.
- **Long pages** are given in parts, and say so. A field's value is never cut:
  sent back, it would delete the rest.

### Reading a form

- Only the form that submits the step counts. A step with several forms, such
  as "choose one of these or create one", returns each as a named option.
  An option takes the name of the row it stands in, because lists have the same
  "Edit" button on every row.
- Labels, required marks, choices, limits and current values come from the form.
- The hidden row that a script copies for "Add another" is not a field.
- Buttons with a name and value, such as `action=publish`, are a choice field.
- A form that holds something private can only be submitted in the browser: Claude
  is not shown what is missing, and submitting without it could lose it.
- Hidden fields are never shown. `submit_step` fills them from the freshly
  rendered form.
- A file field makes the step browser-only. No shipped step has one.

### Submitting

`submit_step` takes the run, the step's slug, an object of answers, and `state`:
a number that every answer about a run gives, which says how many of its steps
were processed by then. So a call that is sent twice is known, also at a step
that stays.

1. The person must be the one who started the run, and must pass the same gate
   as a browser request, checked again on every call.
2. The step named must be the one the run is waiting on, and `state` the number it
   has now. Otherwise nothing is submitted and the answer says where the run stands.
3. The form is rendered again. An answer for a field it does not have, or a
   value that is not one of its choices, is refused by name. This is stricter
   than the screens: a browser can post any field.
4. **Answers are laid over the form's current values,** as a browser sends every
   field. A field Claude leaves out keeps its value; to empty one, Claude sends it empty.
5. They go down the same path as a posted form, and the step validates them as
   always. Its errors come back as the refusal.

The result is one of four: the next step; the same step with errors; the same
step without errors, as after "Add this session"; or finished.

A change that was saved never answers with an error. In particular, metering the
call cannot fail it, since Claude would try again and make the change twice.

**Finishing.** On the screens most runs stop on a last page that only shows a
summary and is never submitted, so the engine never counts them as complete.
When a run reaches a last step that has no form of its own and whose class does
nothing when submitted, the connector submits it, which completes the run and lets a hand-off
return to its parent. `run_status` leaves out runs resting on such a step, so
work finished in a browser is not listed as unfinished. The screens do not change.

`run_status` never returns the run's stored data. That holds more than answers,
such as the network address and details entered at a stopped step. A review step's
own page plays the answers back.

`callcc` hand-offs work as on the screens: the hand-off is an option on the
step, and the answer is then the other workflow's step.

## Who may do what

- **The run gate decides,** through `may_start_workflow`: role, plan, required
  holdings and page authority. It is asked on every call. The connector adds
  rules but never relaxes one.
- **`registry:pages` is new.** It allows the three reading tools. Connections made
  before were told that Claude sees counts and figures, so they keep the ten old
  tools and get the new ones only when the person connects again.
- **`registry:write` is new, and for admins only.** The consent page says in
  plain words that the app can make changes, and offers read-only as a choice.
  Staff can only be given the reading scopes. The role is checked on each call, so
  an admin who becomes staff loses write at once.

## Where Claude stops

**Every step and page is closed to Claude until Registry's code opens it.** The first
draft had it the other way round, and a check of all 119 steps found over a dozen
that its list of stops had missed. Forgetting a step now costs a feature and not
a family's privacy.

A step class says whether it is open. 18 shipped steps use the plain base class
and cannot, so a shipped workflow can also be opened by name, in the code. Neither
is data, so no tenant can open a step.

A closed step gives one of these reasons, and a link to go on in the browser.
Where two apply, the stricter one counts:

| Reason | Claude can bring a run here | Steps |
|---|---|---|
| `money` | yes, but not submit | every step that charges or refunds, and every one that decides or asks for it: refunds, changes, approvals, the platform fee refund exception |
| `access` | yes, but not submit | every step that gives somebody an account with a role: adding a user, and a location's new contact person |
| `agreement` | yes, but not submit | every step that takes agreement to terms: signup's review, the cart, and the offer step of a booking |
| `people` | no | every step about children, families or account holders: checkout, bookings, the day view, make-ups, refunds, changes and decisions; and later the answers people give to workflows a tenant built |
| `not yet` | no | a step nobody has looked at |

**Why `access` is a stop.** Anyone can sign up a tenant, and its name is then on
pages the platform admin's Claude reads. A name written as an instruction could
lead Claude to add its author as an administrator. So the person presses that
button, with the name, address and role in front of them.

**The stop is asked before every step,** also when the engine passes over a step
that has nothing to ask, or a job drives the run on. Submitting an open step can
therefore never run a closed one.

At a stop, the run belongs to the person, so the link works once they are signed
in. `list_workflows` says in advance where each workflow will stop. It leaves out
workflows that are closed from the first step.

**Keeping it honest.** A test finds every shipped step class whose code can reach
Stripe, a family member, an account, a role, terms or people's answers, and fails
if it is open without a written reason. A second test plants a child and a payer
with unmistakable names, reads every page and step that is open, and fails if
either name appears, also in a refusal.

## Asking first

The `submit_step` description tells Claude to show the person the step's
answers and get a yes before calling it. It is marked `destructiveHint`, so
claude.ai also asks for permission.

Registry cannot prove the person saw anything. The connector design's two-step
`propose` and `apply_change` could not either, since Claude would make both
calls. This design relies on Claude asking, on the client's own prompt, on the
stops above, and on a record of what was done.

Page text can contain words typed by other people. A hostile one could try to
instruct Claude. The stops bound the damage: no money, no accounts, no agreement,
no lists of people, and a record of every step. What is left is a wrong program,
class, session, location or offer, which an admin can put right. An offer is the
one that others can act on meanwhile, so it can be taken back:

## Taking back an offer

perigrin, 2026-12-28, on publishing: "allow Claude to do it. We can remove an offer
if there are 0 tenants on that offer and it's not published/live".

Today a published offer can only be replaced by a newer version. Two tasks are
added, on the screens and so for Claude too, for every tenant's offers and not
only the platform's:

- **Take off sale.** Nobody new can accept the offer. Whoever holds it keeps what
  they have, on the terms they accepted.
- **Remove.** Only an offer that is not on sale and that nobody holds or ever
  held, whether tenant or customer. It goes from the lists. One that somebody held
  stays, off sale, because their record points at its terms.

The `submit_step` description tells Claude to say the price, what is sold and
the refund rule in words before it asks whether to publish.

## The record

A new table, `workflow_run_steps`, in every schema: one row each time a step is
processed.

- **Kept:** run, step, time, who did it (a person, or a job on its own), the OAuth
  client if it came through the connector, and how it ended: moved on, stayed,
  refused, or failed. A step can say its own outcome, because some show a refusal
  without reporting one.
- **Not kept:** the answers. They are in the run, and a second copy would need
  its own rules for children's data.
- Rows are only added, and go when their run is deleted.
- `WorkflowRun->process` writes them, and so does going back to change an earlier
  step. Screens, the connector and jobs all leave the same trail. A refund for a
  late payment, which no step makes, and screens that are not workflows are not in it.
- `/admin/connections` shows what each connected app has done, newest first.

## Creating a tenant

`tenant-signup` takes no payment: the person signing up accepts the revenue-share
offer, and the tenant is created. Some of its rules assume a stranger in a browser.

- **The tenant's own admin accepts, when they first sign in.** perigrin,
  2026-12-28: "The tenant should accept when it's admin logs in for the first
  time". A platform admin who creates a tenant for someone else accepts nothing
  for them, neither the terms nor the offer:
  - The tenant is created with its address, its details and its admin, and holds
    no offer. So it has no workflows, and nothing can be published or sold.
  - Whichever admin of the tenant signs in first gets one page, which states the terms
    and the revenue-share rate together. Accepting it accepts the offer, which
    grants the tenant its workflows, and opens its admin screens.
  - Until then every admin address leads to that page, the connector is closed, and
    the public address says that the tenant is not open yet.
  - What is stored on the tenant: who agreed, when, the terms version and the
    offer version. Ordinary signup stores the same from now on; today it stores nothing.
  - Someone who signs up themselves accepts at the review step, as now.
- **Signup limits** exist to stop anonymous abuse: a number of tenants per internet
  address, and a number a day for the whole platform with a waitlist. Neither
  applies to a signed-in platform admin, and a tenant they create uses none of
  the day's places.
- **Telling the new admin.** The last button sends them an invitation, as adding a
  user does. That button is an `access` stop, so the platform admin presses it.
- **The new tenant's admin is always stated.** The person running the workflow
  is never the default.

Tidying that comes with this:

- `TenantPayment` is renamed `CreateTenant`. It has charged nothing since signup
  stopped taking a card. The old name keeps working for stored rows until a later release.
- The review page promises a welcome email with a password and invitations that
  are not sent. It says what happens instead.

## Forms that need help

A step class can describe its fields itself, which replaces what the form says.
Two need it, because a script adds their rows: `tenant-signup/users` and
`workflow-creation/info`. The second waits, since it changes when tenants can
build workflows.

## How it is built

- **One place runs a step.** Starting a run, checking who owns it, stripping
  fields only the server may set, processing a step, and queueing follow-up work
  all live in `Registry::Controller::Workflows` today. They move into a class
  both the web controller and the connector call: about 300 of its 1,090 lines.
  A second copy would drift, and the missed check would be a security bug.
  Signup's agreement check moves into its step at the same time, or a second
  caller could create a tenant that agreed to nothing.
- **Rendering** uses the same pages and data as the screen, including a tenant's
  own copies.
- **Unfinished runs** are found by the person. The screens find them by the browser's cookie.
- **Limits.** The existing rate limit applies.
- **Metering.** Runs are metered as runs, as today. Calls to these tools are
  also metered as `connector_tool_calls`, like the existing ones.

## Order of work

Each is a pull request that stands on its own. The first five can start now.

1. **The record:** `workflow_run_steps`, written by the engine.
2. **One place runs a step:** the move out of the controller, with no change in
   behaviour.
3. **Reading:** `list_workflows` and `read_page`, with the stops and their tests.
   The platform's pages, and a tenant's dashboard and Payments page, work in
   conversation from here.
4. **Running** (built): `registry:write`, consent, `start_run`, `run_status`,
   `submit_step`, and what each app did on `/admin/connections`. Programs,
   classes, sessions, locations and offers work from here. Taking an offer off
   sale and removing it come first in this slice, before Claude may publish one.
5. **Creating a tenant,** and the page on which its admin accepts.
6. **Editing pages.** After the preview. The editor's pages open by link and it saves in
   the background, which the tools cannot do yet, so this slice gets its own short design.

## Testing

- **Every shipped workflow is walked through the connector** as an admin, to its
  end or its stop. A new workflow is covered by being shipped.
- **Nothing is lost:** each open form is submitted with no answers, and what was
  stored before is still there.
- **The hostile name:** a tenant whose name is an instruction is on the pages the
  platform admin reads, and no open step can carry it out.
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
- **By hand:** perigrin sets up a program, an offer and a tenant from claude.ai, and
  presses the last button where Claude stops.

## What this changes in the connector design

| It said | Now |
|---|---|
| Phase 2 has `propose_*` and `apply_change` tools for each kind of change | five generic tools over workflows |
| Operator tools (the fleet, revenue, the runbook) need their own design | they are the platform tenant's pages, read like any tenant's |
| Applied changes are logged with the tool, preview and result | every processed step is recorded, whoever ran it |
| No refunds or money movement; admins only for writes; no rosters | unchanged |

## Left to the builder

- The names of the new classes and of the method a step uses to state a stop.
- How long a part of a long page is, and how tables are laid out as text.
- The wording of tool descriptions and the consent page.
- How the page on which a new tenant's admin accepts looks.
- The name of the helper that holds private details.
