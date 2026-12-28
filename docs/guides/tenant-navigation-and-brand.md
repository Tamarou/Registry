---
stability: 1
covers:
  - lib/Registry/Command/home.pm
  - lib/Registry/DAO/WorkflowSteps/Home.pm
  - lib/Registry/DAO/TenantBrand.pm
  - lib/Registry/Controller/Brand.pm
  - templates/layouts/_menu.html.ep
  - lib/Registry/Theme/V1/FamilyHome.pm
  - themes/1/components/family-home.html.ep
---

# Pages, Homes, Menus and Brand

How a tenant's screens are put together: which workflows are pages and which
are tasks, where each person lands, what their menu lists and why an entry is
missing, how the operator changes a tenant's home and menu, and how a tenant
admin sets the tenant's brand. It ends with where each old address now goes.

The rulings behind all of this are in
[ADR 008](../decisions/008-tenant-driven-navigation-and-brand.md) and its
2026-12-15 amendment. This guide describes the code as it is and does not
repeat them. How the run gate works inside is in
[Workflows](../architecture/workflows.md) ("Pages, homes and menus" and "Who
may run a workflow"). Why a workflow URL answers 403 is in
[How Tenants Gain and Run Workflows](workflow-entitlements.md), section 3.

Who each section serves ([personas](../personas/README.md)):

| Persona | Role here | Sections |
|---|---|---|
| [Alex](../personas/alex.md) | The operator: an admin of the platform tenant `registry`, with a shell on the deployment | All |
| [Rosa](../personas/rosa.md) | The admin of a tenant such as SACP | 1, 2, 4, 5, 6, 7, 9 |

---

## 1. Pages and tasks

Every screen a menu lists is a workflow, reached at `/<slug>`. There are two
kinds, and the only difference is whether the workflow has an `index`
template:

| Kind | Has | `GET /<slug>` | Examples |
|---|---|---|---|
| **Page** | `templates/<slug>/index.html.ep` | Renders the landing page. No run starts. | `user-creation` (People), `offer-publishing` (Payments), `platform-dashboard`, `platform-tenants` |
| **Task** | No `index` template | Starts a run (or resumes the visitor's own unfinished run) and renders its first step. | `program-setup`, `in-studio-day-view`, `session-checkout`, `page-editor` (Pages) |

A landing page's data comes from its first step's `landing_data`, which is
told who is asking. When the first step's class says `page_only`, a
`POST /<slug>` answers 405 and starts nothing. `Home` and `PlatformPage` say it,
because they are pages and nothing more. The page editor says it too, although it
has no `index` template: a `GET` starts its run, and its forms post to that run.

Two rules decide who sees a page, and both are asked before anything renders:

- **The run gate** (`may_start_workflow`) admits the person to the slug, or
  refuses with 403, as described in
  [the 403 checklist](workflow-entitlements.md#3-why-a-workflow-url-answers-403-or-404).
- **Authority in the page.** A shipped page whose authority is not the
  tenant's own (the platform's screens, tenant signup, the fee-refund
  exception) declares a guard on its template's first line,
  `% page_requires('<guard>')`, and `Registry::Guard::%PAGE_AUTHORITY` names
  the same guard. The guard holds whatever workflow row a tenant supplies
  under that slug. This is step 7 of the 403 checklist.

Most pages a tenant admin visits are pages of workflows the tenant already
holds, so no new run right was needed (ADR 008 amendment). A few screens are
still plain routes, reached from panels on a home rather than from a menu
(section 6).

## 2. Homes

A **home** is a workflow whose first step's `metadata` carries three keys:

```yaml
metadata:
  home_for: [admin, staff]   # the roles this is home for
  home_rank: 10              # lower wins when several homes claim a role
  menu:                      # what the shell's Menu lists
    - { slug: program-setup, label: Program setup, group: Programs }
    - { slug: user-creation, label: People,        group: People }
```

A person's home is found on every request:

1. Take the person's role in the request's tenant (their membership's role).
2. List the tenant's workflows whose first step's `home_for` names that role
   (`Registry::DAO::Workflow->homes_for_role`), lowest `home_rank` first, then
   by slug. A home with no rank sorts after every ranked one.
3. Use the first one the run gate admits them to. Claiming a role grants
   nothing: a home the person may not start is skipped.
4. With none, the person's home is `/`, the tenant's storefront.

Only the request tenant's own schema is read. A signed-out visitor has no
home, and the brand in the bar links to `/`.

Where a person meets their home:

- **Sign-in** lands them there, unless the sign-in carried a safe return
  address on the same tenant.
- **The brand** in the shell's bar links there, on every page.
- **A finished task** with nothing to return to redirects there. A run that
  a continuation (callcc) started still returns to its parent run. Under HTMX
  the redirect is sent as `HX-Redirect`.
- **The 403 page** has a "Go to your home page" button.

### The shipped homes

| Home | `home_for` | Rank | Address | Who gets it |
|---|---|---|---|---|
| `platform-dashboard` | `admin` | 0 | `/platform-dashboard` | The platform admin on the platform host. It is never copied to a tenant, and its page requires `platform_admin`. |
| `admin-dashboard` | `admin`, `staff` | 10 | `/admin-dashboard` | A tenant's admins and staff. The platform's staff, and its admins if the platform dashboard is refused them. |
| `tenant-storefront` | `parent`, `student` | 10 | `/` | Families. Signed out it is the program listing; signed in as a parent or student it adds the family panels above it. |

The default menus:

| Home | Group: entries |
|---|---|
| `platform-dashboard` | Platform: Tenants, Revenue, Usage, Runbook, Settings. Platform tenant: People, Payments, Pages. |
| `admin-dashboard` | Today: Day view, Make-up booking. Programs: Program setup, Class setup, Class schedule, Locations. People: People. Money: Payments, Requests. Site: Pages. |
| `tenant-storefront` | Book: Register for a program, Book a class. My bookings: Change a booking, Drop a booking. |

Each tenant holds its own copy of these workflows, so the operator can change
one tenant's home without touching another's (section 3). A changed default
reaches a tenant only through a data migration, which moves only copies still
equal to the previous default and names each copy it skips in a NOTICE
(`admin-dashboard-home`, `storefront-family-home`).

The menu is only the bar's list. What a home's page shows (its panels and
their links) is its page. An `.ep` page only the operator can change. A page in
Markdown, such as the storefront, an admin with the page editor can change
(section 8).

## 3. Showing and setting a home and menu (operator)

Tenants have no editor for their homes and menus. The operator changes them with the
`registry home` command, run on the deployment (ADR 008, decision 1). Shell
access to the deployment is the authority; the command asks no other.

```bash
carton exec ./registry home show <tenant> <workflow-slug>
carton exec ./registry home set  <tenant> <workflow-slug> <file.json>
```

`<tenant>` is the tenant's slug (`registry` for the platform). `<workflow-slug>`
is a workflow in that tenant's schema.

### Show

`show` prints the home keys of the workflow's first step as JSON. A workflow
that is not a home prints `{}`.

```bash
carton exec ./registry home show sacp admin-dashboard
```

```json
{
   "home_for" : [
      "admin",
      "staff"
   ],
   "home_rank" : 10,
   "menu" : [
      {
         "group" : "Today",
         "label" : "Day view",
         "slug" : "in-studio-day-view"
      },
      ...
   ]
}
```

### Set

`set` reads a JSON object from a file and makes the workflow that home. For
example, to give SACP's admins and staff a shorter menu, with People first:

```json
{
  "home_for": ["admin", "staff"],
  "home_rank": 10,
  "menu": [
    { "slug": "user-creation",      "label": "People",       "group": "People" },
    { "slug": "in-studio-day-view", "label": "Day view",     "group": "Today" },
    { "slug": "program-setup",      "label": "Programs" },
    { "slug": "offer-publishing",   "label": "Payments",     "group": "Money" }
  ]
}
```

```bash
carton exec ./registry home set sacp admin-dashboard sacp-admin-home.json
```

On success it prints `sacp: admin-dashboard is now this home:` followed by
what `show` prints. The change shows on the tenant's next page load.

What `set` does:

- It replaces all three home keys on the first step's metadata. **A key the
  file leaves out is removed**: a file without `menu` leaves the home with no
  menu. Every other metadata key is kept.
- It writes the step in one statement, or not at all.
- It validates everything first (`Registry::DAO::Workflow->set_home`). The
  shipped homes are held to the same rule by a test.

The file's shape:

| Key | Required | Value |
|---|---|---|
| `home_for` | yes | A list of roles: `parent`, `student`, `staff`, `admin` |
| `home_rank` | no | An integer; lower wins |
| `menu` | no | A list of entries, in the order the bar shows them |
| `menu[].slug` | yes | A workflow slug in this tenant's schema (lowercase letters, digits, `-`, `_`) |
| `menu[].label` | yes | The link's text |
| `menu[].group` | no | The group's name. Entries sharing a group sit in one dropdown, where the group is first named. Entries with no group are listed outside any group. |

A menu entry is a slug, never a URL, and its text is escaped when shown. So a
menu can arrange and hide links, and can never grant a page or inject markup.

### Add Pages to a menu that was changed

Pages opens the page editor. Two deploys added it: `platform-pages-menu` to the
platform's menu, and `solo-grants-page-editor` to the menu of `admin-dashboard` in
every schema. Each did so only where the menu was still the default. Where it was not,
the deploy said so in a NOTICE that names the tenant. Its admin can open `/page-editor`
all the same. To add the entry yourself:

1. Save what the home is now. `set` replaces all three keys, so start from this
   file and never from an empty one:

   ```bash
   carton exec ./registry home show <tenant> admin-dashboard > home.json
   ```

   For the platform's own home, the tenant is `registry` and the workflow is
   `platform-dashboard`, here and in step 3.

2. In the file, add this entry at the end of the list `menu`, with a comma before
   it:

   ```json
   { "slug": "page-editor", "label": "Pages", "group": "Site" }
   ```

   In the platform's own home the group is `Platform tenant`.

3. Make it the home:

   ```bash
   carton exec ./registry home set <tenant> admin-dashboard home.json
   ```

It prints the home with the new entry, and Pages is in the admin's menu on the next
page. A tenant that does not hold Solo sees no entry, because the menu shows only what
the viewer may open.

### What `set` refuses

Each refusal exits non-zero, prints the reason and writes nothing:

| Message | Cause |
|---|---|
| `no tenant: <tenant>` | No tenant has that slug |
| `cannot read <file>` | The file is missing or unreadable |
| `<file> is not valid JSON: …` | The file does not parse |
| `<file> must be a JSON object` | The file is a list or a scalar |
| `home takes no key: <key>` | A key other than `home_for`, `home_rank`, `menu` |
| `home_for must be a list of roles` | `home_for` is missing or not a list |
| `unknown role <role>` | A role outside `parent`, `student`, `staff`, `admin` |
| `home_rank must be an integer` | A string, a fraction or `null` |
| `menu must be a list` | `menu` is not a list |
| `menu entry must be a mapping` | An entry is not an object |
| `menu entry takes no key: <key>` | An entry key other than `slug`, `label`, `group` (`url`, `href` and the like) |
| `menu entry is not a workflow slug: <value>` | The slug is missing, or is a path or URL |
| `menu entry <slug>: label must be text` | The label is missing, blank or not a string |
| `menu entry <slug>: group must be text` | The group is blank or not a string |
| `menu entry names no workflow here: <slug>` | The tenant's schema has no such workflow |
| `no workflow here: <slug>` | The workflow to make a home does not exist in that tenant |

A valid menu can still name a workflow some viewers may not start. That is
not an error: the gate hides the entry from them (section 4).

## 4. Why a menu entry is missing

The shell builds the menu on every request (the `home_menu` helper, rendered
by `templates/layouts/_menu.html.ep`). It shows an entry only when all of
these hold. Check them in order:

1. **Is it this person's home?** The menu comes from the home resolved in
   section 2. A person with another role, or one for whom a lower-ranked home
   was admitted, sees that home's menu. A person with no home sees only the
   group Account.
2. **Is the entry in that home's menu?** Run
   `registry home show <tenant> <home>`. A copy the operator changed, or a
   copy a default-home migration skipped, may differ from the default.
3. **Is the entry well formed?** An entry with no plain slug, or a label or
   group that is not text, is dropped. `set` never writes one; a row edited
   by hand might hold one.
4. **Does the run gate admit this person to the entry's workflow?** The menu
   asks `may_start_workflow`, the same question the gate asks at `/<slug>`.
   An entry is hidden when the tenant holds no copy of the workflow, when the
   copy's `roles` do not include the person's role, when it is disabled or
   background, when the tenant lacks a holding it requires, when there is no
   live run right, or when the person fails the page's declared authority.
   The reasons are those of
   [the 403 checklist](workflow-entitlements.md#3-why-a-workflow-url-answers-403-or-404).
   Opening `/<slug>` as that person shows which.

For example, staff do not see Payments, Class setup, Class schedule,
Requests or Pages on the admin home: those workflows admit `admin` only.
Students do not see Change a booking or Drop a booking: those admit
`parent`, `admin` and `staff`.

The bar's Menu lists nothing a person cannot open, so a person who can open a
page that the bar does not list should find it on a home panel (section 6).

## 5. The shell

Every page renders in one shell, `templates/layouts/app.html.ep`. Its anatomy
and classes are in [the design system](../design-system.md), section 4.5.
What a reader sees:

- **The bar** holds the brand (logo and display name), which links to the
  viewer's home. Signed in, it also holds the menu. Signed out, it holds
  "Sign in" instead.
- **Account** is the last group of the menu, for everyone who is signed in, also
  when their home has no menu: **Add a passkey**, and **Sign out**, which leads to
  the public front page. It belongs to the shell, so no home's `menu` lists it or
  can take it away. Do not name a group of your own "Account".
- **From 768px** each menu group is a dropdown in the bar.
- **Under 768px**, with script, a Menu button opens the menu as a full-screen
  sheet (a modal `<dialog>`). Close, Escape, choosing an entry, or widening
  past 768px closes it.
- **Under 768px, without script**, the menu is plain links on a line of its
  own in the bar, and there is no Menu button.
- **The footer** reads "Powered by Registry" on every tenant host, and is
  absent on the platform host.
- **A refusal** renders the 403 page in the shell: "You do not have access to
  this page", with a button to the viewer's home. It says nothing about what
  was refused. A signed-out visitor refused for their role is sent to sign in
  instead. A JSON client gets `{"error":"Forbidden"}`. An HTMX panel that is
  refused shows the refusal where its content would have gone.

The workflow layout (`layouts/workflow`) extends the shell, so a task's steps
have the same bar and the same way home.

## 6. Pages no menu lists

A menu names only workflows. A few pages are plain routes with their own
guards, and a few workflows are left off every default menu. They are reached
from panels and links on a home page:

| Page | Reached from | Who |
|---|---|---|
| `/admin/domains` | Admin home, Settings | admin |
| `/admin/connections` | Admin home, Settings | admin, staff |
| `/admin/brand` | Admin home, Settings | admin |
| `/admin/messaging` | Admin home, Settings | admin |
| `/workflow-creation` | Admin home, Settings | whoever its run gate admits (admin) |
| `/program-creation`, `/program-location-assignment` | Admin home, Programs panel | whoever each run gate admits |
| `/entitlement-decision` | Admin home, pending requests panel (also in the menu) | admin |
| `/messages` | Messages panel on the admin home and the family home | admin, staff, parent, student |
| `/teacher/attendance/:event_id` | Admin home, today's events panel, one link per event | admin, staff |
| `/admin/domains`, `/admin/connections`, `/admin/brand`, `/workflow-creation` | Platform home, Settings | platform admin |
| `/messages`, `/platform/jobs` (Minion's dashboard), `/platform-fee-refund-exception` | Platform home, More | platform admin; `/platform/jobs` and the fee-refund exception for an operator only |

A link to a workflow shows only when the run gate admits the viewer, and a
link to a route only when the viewer passes its guard.

A panel is an element with `data-home-panel` and `hx-get`. HTMX fetches the
panel's URL with `HX-Request: true`, and any page answers such a request with
its body alone, without the shell. So a home can embed another workflow's
landing page as a panel, as the platform home embeds its five platform pages.

### The orphan check

`t/security/every-page-is-reached.t` keeps this true. It lists every `GET`
route without a placeholder and every workflow that is not background, in the
platform's schema and a tenant's. Then it signs in as each audience (platform
admin, tenant admin, staff, parent, student, and a signed-out visitor on each host) and
collects what their home reaches: its menu, its panels and the links inside
them, and the continuations its menu pages offer.

A page passes when an audience that can use it reaches it from its own home.
Redirects, fragments and non-HTML answers are not pages. The few pages a
journey sends a person to, rather than a home, are listed in the test with a
reason, and an entry that stops being true fails the test.

**Adding a page** therefore means one of: listing its workflow in a home's
menu, linking it from a home's panel, or adding an exception with its reason.

## 7. Families and students

The family home is the tenant's storefront. Signed in as a parent it shows
these panels above the program listing: My bookings, Upcoming events, Recent
attendance, Waitlist and Messages.

The panels are the platform web component `family-home`. To add or move one, change
the list in its class, `lib/Registry/Theme/V1/FamilyHome.pm`. The HTML around each
panel is in `themes/1/components/family-home.html.ep`. How such a component works is
in [Pages in Markdown](../architecture/pages.md#writing-a-platform-web-component).

A student is family too (ADR 008, decision 10), and lands on the same home,
with less:

- **Bookings:** only the bookings the student holds. A booking a parent made
  for a child is not shown to a student.
- **Money:** a plan, a past-due state or a pay link shows only for a booking
  the student pays for.
- **Panels:** My bookings and Messages only.
- **Messages:** only those addressed to the student. Students cannot compose.
- **Menu:** Register for a program and Book a class. Change a booking and
  Drop a booking are hidden, and their URLs answer 403, because those
  workflows do not admit students.

Program creation (`program-creation`) is admin only. Staff do not see "New
program" on the admin home, and program setup's checklist does not offer it
to them. The migration `program-creation-admin-only` narrowed every stored
copy still on the old `[admin, staff]` default, and named each edited copy it
kept in a NOTICE.

### Whom messages reach

A tenant admin chooses whom the tenant's program, session, location and
tenant-wide messages reach, at `/admin/messaging` (admin only, linked from the
admin home's Settings panel):

| Choice | Reaches |
|---|---|
| The people paying and the attendees (the default) | Everyone paying for a booking, and everyone holding one who has an account. A child with no account of their own is reached through whoever pays. |
| The people paying | Whoever pays for each booking. An attendee someone else pays for receives nothing. |
| The attendees | Whoever holds each booking and has an account. A booking held by someone with no account, such as a young child, reaches nobody: their family is not messaged. |

The page counts the current bookings held by someone with no account, which
"The attendees" would leave unreached. When the tenant's choice is the default, whoever composes a message may
narrow it to payers or attendees for that one message. A message may never
reach wider than the tenant's choice: compose refuses it with 400 and sends
nothing. The setting is stored in `registry.tenants.message_reach`; `NULL` is
the default.

## 8. Changing a home's page

Who can change a home's page depends on its kind:

| Home | Its file | Who changes it |
|---|---|---|
| Admins and staff | `templates/admin-dashboard/dashboard-overview.html.ep` | The operator. It is an `.ep` page, and every tenant is shown the same file |
| Families | `themes/1/pages/tenant-storefront/program-listing.md` | An admin with the page editor, for their own site only. It is a page in Markdown |

To change the file itself, change it and deploy. The page in Markdown is then
changed only for tenants that show the original.

So a tenant changes its storefront itself: its admin chooses Pages in the menu, looks at a
preview and saves. [Editing your pages](editing-pages.md) takes them through it. Every
tenant on Solo has the page editor.

What a deploy runs is in
[the platform tenant bootstrap runbook](../operations/platform-tenant-bootstrap.md),
section 4.

---

## 9. Setting the brand (tenant admin)

The brand is what every page on a tenant's host shows: in the bar, in the
browser tab's title and in the accent colour of buttons and links. A tenant
admin sets it at **`/admin/brand`**, linked from the admin home's Settings
panel. Staff are refused with 403. The platform admin sets the platform's
brand at the same address on the platform host.

The page has three fields. Each is optional, and an unset field falls back:

| Field | Shown as | Unset means |
|---|---|---|
| Display name | The bar's name, and the end of each page's title ("<page> - <display name>") | The tenant's name |
| Accent colour | Buttons and the primary colour, in both schemes; a lighter variant for links in the dark scheme | The design system's palette |
| Logo | Beside the name in the bar | No logo |

Saving checks every field before it stores any. A refusal answers 400, shows
the reason on the form, keeps what was typed, and changes nothing. A blank
display name or accent returns that field to its fallback. "Remove the logo"
deletes the logo.

What each check refuses:

- **Display name:** more than 80 characters, or control characters.
- **Accent colour:** anything but `#rrggbb`. It must also reach 4.5:1 contrast
  against the light card, carry white text at 4.5:1, and lighten to a dark
  variant that reaches 4.5:1 against the dark card. The message names the
  surface that failed and the ratio reached, for example
  `accent #f4c542 reaches only 1.58:1 against the light card; it needs 4.5:1`.
  Pick a darker or more saturated shade. The rule is ADR 008, decision 6.
- **Logo:**
  - The file must end in `.svg`, `.png` or `.webp`. The extension decides the
    type; an upload the browser labelled as a different type is refused.
  - It may be at most 262144 bytes (256KB). A larger upload is refused, and
    one past the server's request limit answers 413.
  - A PNG or WebP must be a complete, well-formed image with nothing after
    it.
  - An SVG is parsed with entities and network access off, and every element
    and attribute must be on an allowlist (shapes, text, gradients, clipping
    and reuse). Anything else (a script, an event handler, an external
    reference) is refused, never stripped. The stored SVG is the cleaned
    copy.

The logo is served at **`/brand/logo/<sha256>.<ext>`**, where the name is the
hash of its content. The URL is public and is cached for a year
(`Cache-Control: public, max-age=31536000, immutable`). It is sent with its
own strict Content-Security-Policy, which sandboxes it, and it never reads or
sets the session. Only the host tenant's current logo is served: an old hash,
or another tenant's, answers 404. A new logo therefore gets a new URL, and
pages pick it up at once.

The brand is stored in `registry.tenant_brands`, one row per tenant, through
`Registry::DAO::TenantBrand`.

## 10. Old addresses and where they go

Each old address answers a redirect to its new place, behind the guard it
always had. Bookmarks keep working.

| Old address | Now goes to | Notes |
|---|---|---|
| `/admin/dashboard` | `/admin-dashboard` | The admin and staff home. Its `/admin/dashboard/<panel>` fragment routes stay. |
| `/admin/people` | `/user-creation` | People is `user-creation`'s landing page. The `POST /admin/people/:id/…` actions stay. |
| `/admin/billing` | `/offer-publishing` | Payments is `offer-publishing`'s landing page (admin only). `/admin/billing/connect`, `/refresh` and `/return` stay. |
| `/parent/dashboard` | The viewer's home | The family home is `/`. The `/parent/dashboard/<panel>` fragment routes stay. |
| `/teacher/` and `/teacher/dashboard` | The viewer's home | The admin home's today's events panel. `/teacher/attendance/:event_id` stays. |
| `/platform/` | `/platform-tenants` | Platform admin only |
| `/platform/tenants`, `/platform/runbook`, `/platform/settings` | `/platform-tenants`, `/platform-runbook`, `/platform-settings` | Platform admin only. The `POST /platform/settings/:key` action stays. |
| `/platform/revenue`, `/platform/usage` | `/platform-revenue`, `/platform-usage` | Operator only. The `POST /platform/usage/limits/…` action stays. |

`/platform/jobs` (Minion's dashboard) is not a workflow and stays where it
is, operator only, linked from the platform home for an operator. `/admin/domains`, `/admin/connections`,
`/admin/brand`, `/admin/messaging` and `/messages` stay routes (section 6).
