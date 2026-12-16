# Tenant-configured navigation and brand, mobile first

Design for ADR 008 (`docs/decisions/008-tenant-driven-navigation-and-brand.md`,
accepted 2026-12-14; minute `docs/assessments/008-tenant-driven-navigation-and-brand.md`).
The ADR records what was decided; this spec says how it is built. Where this spec and
the ADR disagree, the ADR wins.

Audit: https://claude.ai/artifact/CK72WQkfbtRyFwCjru21Pe. Security issue found during the
assessment: https://github.com/Tamarou/Registry/issues/566.

## Intent

Each tenant's UI is its own configuration of primitives Registry already has. Alex's
platform tenant sells Registry to tenants; a program tenant sells sessions and classes to
families. Neither is a type in code. The operator (Alex) configures each tenant's homes
and menus for now.

## Goals

- **Homes.** Sign-in lands each person on their tenant's home for their role, a
  single-step workflow whose step metadata lists its menu.
- **Menus.** Plain links to workflows, shown only when the run gate would admit the
  viewer. Tasks start a run; pages are landing pages and start none.
- **Pages as landing pages.** Every page in a menu is a workflow's landing page: of the
  workflow it fronts, or of a thin single-step workflow whose landing page is that page.
  Old routes redirect.
- **The way back.** The shell's home link always; a finished task returns home.
- **Authority in the page.** A page whose authority is not the tenant's checks it in the
  code that produces the page, told who is asking (ADR 008 decision 3; closes #566).
- **Brand.** Display name, logo, one accent, chosen by host; logos edge-cached.
- **One mobile-first shell**, a styled 403, and the section-13 helper classes retired.

## Non-goals

- A tenant-facing editor. The operator configures through data migrations and an
  operator-only command for now (decision 1).
- A dashboard panel catalogue. A home's template composes panels.
- Theming beyond name, logo and accent. Removing the older program-* workflows. New roles.

## Design

### Homes

A home is a single-step workflow whose step carries the following in `metadata`. The
step keeps its own class (`AdminDashboardOverview`, `ProgramListing`); only a home with
no class of its own (`platform-dashboard`) uses a new `Registry::DAO::WorkflowSteps::Home`.
A home's URL is `/<slug>`, except the storefront's, which is `/`.

```yaml
metadata:
  home_for: [admin]   # roles this is home for
  home_rank: 10       # lower wins when several homes claim a role; ties break by slug
  menu:
    - { group: Programs, label: Sessions, workflow: session-setup }
    - { group: People,   label: People,   workflow: user-creation }
```

- **Resolution.** `Workflow->homes_for_role($db, $role)` (DAO) returns the tenant
  schema's workflows whose first step's `metadata.home_for` contains the role, ordered by
  `home_rank`, then slug. The app takes the first that `may_start_workflow` admits. With
  none, the person lands on `/` (the tenant's storefront), which always renders.
- **Sign-in** uses it in place of `%HOME` (`Controller/Auth.pm`).
- **The menu** is that home's `menu`, each entry shown only if `may_start_workflow`
  admits the viewer, in listed order and groups.
- **Defaults** are held workflows wherever one fits, so tenants need no new run right
  (ADR 004: a new right means a new Solo version):
  - `admin-dashboard` is the tenant admin **and staff** home (`home_for: [admin, staff]`,
    rank 10). Its `roles` are already `[admin, staff]`. Its menu lists both audiences'
    entries; the gate hides what staff may not start, and its template shows a panel only
    when the viewer's role admits the panel's route.
  - The tenant's **storefront** workflow (`tenant-storefront` by default, whichever
    `storefront_workflow` serves `/`) is the **family** home (`home_for: [parent,
    student]`). Signed out it is the program listing it is today; signed in as a parent or
    student it adds the family panels (today's `/parent/dashboard` fragments, waitlist
    status, messages) above the listing.
  - `platform-dashboard` (rank 0, `requires_holding: operator`) is new, and needs no
    Solo version: the platform holds every workflow at import.
- **Operator configuration.** Data migrations, plus `registry home show|set <tenant>
  <workflow>` (operator-only CLI, writes a held copy's step metadata through a DAO method
  that validates it: known roles, workflow slugs only, labels as text). Changed defaults
  reach tenants by data migration, skipping copies that differ from the previous default.

### Tasks and pages

- A **task** is any workflow without an `index` template: `GET /<slug>` starts its run.
- A **page** is a workflow with an `index` template: `GET /<slug>` renders the landing
  page and starts no run.
Pages go to held workflows first; a thin new workflow is the last resort, because each
one a tenant needs is a run right in a new Solo version.

| Page today | Becomes | Why it fits |
|---|---|---|
| `/admin/people` | `user-creation`'s landing page | Lists people, offers "Add a user" (ADR 008's own example) |
| `/admin/billing` (Stripe Connect) | `offer-publishing`'s landing page | Selling needs a connected account: account status, the tenant's offers, "Publish an offer" |
| `/parent/dashboard` | the family home (the storefront, signed in) | It was the family's home already |
| `/teacher/` | a panel on the staff home (today's events, each linking to `/teacher/attendance/:event_id`) | Attendance is per event; the list is a home panel, not a page |
| waitlist (admin and parent) | panels: `admin_dashboard_waitlist_management` on the admin home, waitlist status on the family home | Already fragments |
| `/admin/domains`, `/admin/connections`, `/admin/brand` | stay routes, linked from a "Settings" panel on the admin home (admin only) | No held workflow fronts them; rarely visited (ADR 008 amendment, 2026-12-15) |
| `/messages` | stays a route, linked from a messages panel (unread count, recent) on the admin and family homes | Same |
| `/platform/*` | thin workflows `platform-tenants`, `platform-revenue`, `platform-usage`, `platform-runbook`, `platform-settings` | Platform only; no Solo version needed |

Each moved page's old route redirects to its new place. Minion's `/platform/jobs`
cannot be a landing page; the platform home links to it. Pages that stay routes keep
their route guards, are never menu entries, and get the shell like every page.

**No new tenant workflow, so no new Solo version** (ADR 008 amendment, 2026-12-15).

### Authority in the page (decision 3; issue #566)

- `landing_data` is told who is asking: `Workflows#index` passes the controller's
  requester (user, tenant role, tenant) to `landing_data`.
- A landing page or step whose authority is not the tenant's checks it there, with the
  same predicates the routes use (`is_platform_admin`, `is_operator`), and returns a
  refusal the controller renders as 403. All `platform-*` page workflows do.
- **Templates fetch nothing themselves.** A landing template renders only what
  `landing_data` returns; any template that queries through `dao` today has that moved
  into its step. `t/security/landing-templates-fetch-nothing.t` fails on a `dao`/`$db`
  call in an `index` template.
- **Audit first** (issue #566): list every shipped `index` template and step class a
  tenant-authored row could reach, and what each reads; the list sets the scope.
- **The template's declaration is the primary control.** A platform or cross-tenant
  template's first line is `% page_requires('<guard>')`, and `Registry::Guard::%PAGE_AUTHORITY`
  names the same guard for it, so the renderer refuses it (a typed `Registry::Refusal`
  that `around_action` renders as 403) and the run gate refuses its slug, whatever row,
  class or stored copy a tenant supplies.

### The way back

The shell's brand/home link goes to the viewer's home. A run that completes with a
continuation redirects to its parent (today). A run that completes with none redirects to
the person's home instead of answering `201 DONE` (`Controller/Workflows.pm`, the two
`render(text => 'DONE', status => 201)` sites); for an anonymous person with no home,
`/`.

### HTMX fragments

One hook stashes `_htmx_fragment` for `HX-Request` (not `HX-Boosted`), and the fragment
path also skips `extends` (today only `% layout` is skipped,
`lib/Registry.pm:183-190`). A landing page requested by HTMX renders without the shell,
so homes embed them as panels.

### Brand

`registry.tenant_brands` (one row per tenant; `display_name`, `accent_color`, `logo`,
`logo_type`, `logo_sha256`, `updated_at`, `updated_by` without a foreign key).

- **Accent** (decision 6): >= 4.5:1 against the light card; white text on it >= 4.5:1;
  a derived lighter variant >= 4.5:1 against the dark card, used for dark-mode text and
  links only.
- **SVG** parsed with entities and network off, walked against an allowlist; refused,
  not stripped.
- **Logo URL** `/brand/logo/<sha>.<ext>`: public, reads only this tenant's row, 404 for
  any other sha, strict CSP with `sandbox`, `Cache-Control: public, max-age=31536000,
  immutable`, and **no `Set-Cookie`** (the route never touches the session), so Render's
  edge cache for web services can hold it. The extension keeps it cacheable under the
  "static file types" setting. Edge caching is enabled on `registry-app` (Render setting;
  recorded in `render.yaml` if the Blueprint supports it, else in the deploy notes).
- **CSP.** The `after_dispatch` hook sets the shared policy only when a response has
  none; ADR 001 gains a one-line amendment.

### Shell, CSS, roles

As ADR 008 decisions 7-10: `layouts/app` (bar <= 56px under 768px, Menu sheet of the home
menu, dropdowns from 768px, "Powered by Registry" on tenant hosts, 403 page in the shell);
`app.css` section "Page shell" base-first; section-13 helpers retired by
`t/unit/no-utility-classes.t`; `.hidden` (section 14) stays; `instructor` removed;
students on the family home (the storefront, signed in), scoped to entitlements they hold (`holder_user_id`).

## Sequence

1. Brand (with edge-cached logos and the CSP change).
2. Gates and authority: guard predicates, `requires_holding`, `may_start_workflow`,
   `landing_data` told the requester, the #566 audit and fix, the fragment hook.
3. Pages as landing pages: held workflows first, then the platform's thin workflows,
   and redirects.
4. Homes: resolution, the defaults on held workflows, sign-in, the operator CLI, the
   redirect home on completion. No Solo version.
5. The shell and every template moved onto it.
6. Students.
7. Coverage test and tenant-host journeys.

## Constraints

100% pass rate, no skips; no mocks of Registry's own code; no SQL outside
`lib/Registry/DAO/`; migrations expand only, data changes verified by data;
design-system classes only; "tenant", never "studio".

## Testing

- **Homes:** each persona lands on its home; every shown menu entry opens (<400);
  a finished task lands home; an operator-edited menu survives a default-menu migration;
  with no home, `/`.
- **Authority:** a tenant admin who authors a workflow under each platform page's slug
  gets 403 from that page (the #566 probe, inverted); landing templates fetch nothing.
- **Brand:** accent boundaries; SVG refusals; logo headers, no `Set-Cookie`, 404 for any
  non-current sha.
- **Shell (Playwright):** per persona at 375px, bar <= 56px, menu works, zero overflow at
  four widths.
- **Coverage:** every workflow and page route has a tagged journey or an exclusion.

## Left to the builder

Menu labels and groups in the defaults; which panels each default home embeds; the
sheet's element, if focus and `aria-expanded` are right.
