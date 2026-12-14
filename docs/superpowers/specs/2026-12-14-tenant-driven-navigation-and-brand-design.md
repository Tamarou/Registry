# Tenant-configured navigation and brand, mobile first

Draft for perigrin's approval, 2026-12-14; revised the same day after round 2 of
the plan's assessment, when perigrin replaced the computed nav with
tenant-configured homes built from existing primitives. The decisions are
recorded in `docs/decisions/008-tenant-driven-navigation-and-brand.md`; this
spec says how they are built.

Audit: https://claude.ai/artifact/CK72WQkfbtRyFwCjru21Pe (260 pages crawled on a real
tenant host as admin, staff, student, parent, anonymous and the platform admin, plus
five journeys at four widths).

## Intent

Each tenant shapes its own UI to what its business does. Alex's platform tenant
sells Registry to tenants: its home is tenants, plans, revenue, usage and
operations. A tenant that runs programs for families has sessions, classes,
attendance and payments. Neither is a "type": each is the tenant's own
configuration of the same primitives.

Today none of that is true:

- One `$role` check in `layouts/dashboard.html.ep` picks the links: staff see
  links that 403, and the platform admin gets the studio set.
- Sign-in sends each role to a hard-coded page (`%HOME`,
  `lib/Registry/Controller/Auth.pm:53`).
- The nav is 412-450px tall and sticky on an 812px phone.
- Workflow steps, messages, waitlist, API keys and sign-in have no way onward or back.
- Every signed-in page says TINY ART EMPIRE; `registry.tenants` has only `name`.
- `require_role` answers a bare, unstyled `Forbidden`.
- `app.css` is desktop-first and defines Tailwind-named helpers the design
  system forbids.

## Goals

- **Homes.** Each person lands on, and can always return to, their tenant's
  home for their role: a single-step workflow the tenant can edit.
- **Menus.** A home's step metadata lists its menu; the shell shows the viewer's
  home menu, filtered so no shown entry can refuse.
- **Pages as panels.** Existing pages embed in homes and in thin page workflows
  through HTMX, so nothing is rebuilt to fit the model.
- **The way back.** A menu entry opens as a callcc continuation of the home
  run, so finishing returns home.
- **Brand.** Display name, logo, one accent, chosen by host, with a "Powered by
  Registry" credit on tenant hosts.
- **One mobile-first shell**, a styled 403, and the helper classes retired.

## Non-goals

- A visual editor for homes and menus. Tenants edit their copies through the
  existing workflow and template editing; a dedicated editor is a follow-up.
- Configurable dashboard panels as their own model. A home's template already
  composes panels; a panel catalogue is a follow-up if needed.
- Any theme beyond name, logo and accent.
- Removing the older program-* workflows (a separate issue).
- New roles.

## Decisions

See ADR 008. Owner rulings recorded there: tenant-configured UI from existing
primitives (decisions 1-4); host chooses the brand (5); brand fields and the
amended accent rule (6); one shell (7); mobile-first CSS (8); teacher is staff
(9); students get the family home, limited to bookings they hold (10).

## Design

### Homes and menus

A **home** is a single-step workflow whose one step carries, in `metadata`:

```yaml
steps:
  - slug: home
    class: Registry::DAO::WorkflowSteps::Home
    metadata:
      home_for: [admin]       # roles this is home for
      home_rank: 10           # lower wins when several homes claim a role
      menu:
        - { group: Programs, label: Sessions,  workflow: session-setup }
        - { group: People,   label: People,    workflow: people }
```

- **Resolution.** `Workflow->home_for($db, $role, $runner)` (DAO, so its JSON
  query stays in `lib/Registry/DAO`) returns the lowest-`home_rank` workflow in
  the request tenant's schema whose `home_for` contains the role and which the
  run gate admits. The platform's home ranks first but carries
  `requires_holding: operator`, so on a tenant without the operator right it is
  not admitted and that tenant's own admin home wins. No code names a tenant.
- **Sign-in** lands on the resolved home, replacing `%HOME`. With none, `/`.
- **The menu** is the home step's `menu` list. The shell renders the entries the
  run gate would admit for this person (a non-rendering `may_start_workflow`),
  in the listed order and groups.
- **The way back.** Each entry submits to the home run's callcc route
  (`POST /<home>/<run>/callcc/<target>`); the continuation returns to the home
  when it completes. The person's home run is found or created per session, as
  `Workflows#index` does for a single-step workflow.
- **Editing.** A tenant's copy of a home (its step metadata and template) is its
  own. Template copies refresh when unedited; workflow copies never refresh
  (`Tenant->_reconcile_tenant` leaves a held copy alone), so a changed default
  menu reaches existing tenants only through a data migration that updates
  copies whose metadata still equals the previous default.

Default homes shipped by registry:

| Home | `home_for` | Menu (default) | Panels (embedded) |
|---|---|---|---|
| `platform-dashboard` (new, not in Solo, `requires_holding: operator`) | admin | Tenants, Plans (offer-publishing), Revenue, Usage, Runbook, Fee refunds, People, Settings, Brand | tenants needing attention, revenue summary |
| `admin-dashboard` (exists) | admin | Sessions, Classes, Schedule, Offers, Locations, Day view, Make-up bookings, Requests, People, Add a user, Messages, Payments, Brand, Domains, Templates, Connected apps | its existing panels |
| `staff-home` (new) | staff | Day view, Attendance, Make-up bookings, Locations, People, Messages, Connected apps | today's events |
| `family-home` (new) | parent, student | Book, Messages, Waitlist | upcoming events, recent attendance (the parent dashboard's fragments) |

### Pages as workflows

Every menu entry is a workflow. A page that is not one gets a **thin page
workflow**: one step, the same `roles` its route's guard admits, and a template
that embeds the page by `hx-get`. The page keeps its own guard, so a mismatch
shows as a refused panel and a test catches it.

Thin page workflows: `people` (`/admin/people`), `payments` (`/admin/billing`),
`domains`, `connected-apps`, `messages`, `waitlist`, `brand` (`/admin/brand`),
`attendance` (`/teacher/`), `parent-dashboard` (`/parent/dashboard`), and the
platform screens `platform-tenants`, `platform-revenue`, `platform-usage`,
`platform-runbook`, `platform-settings` (those five with
`requires_holding: operator` or the platform-admin check their routes use).
Minion's `/platform/jobs` is a full application and cannot be embedded; the
platform home's template links to it directly.

**Fragments.** Any page requested with `HX-Request` (and not `HX-Boosted`)
renders without its layout. Today only `Workflows` sets `_htmx_fragment`
(`lib/Registry.pm:185-189`); one hook makes it general.

**Run rights.** Under ADR 004 tenants reach a workflow through a platform offer
that grants it. The new default homes and thin page workflows (not the
platform's) ship in a new Solo version that adds their run rights, following
`sql/deploy/retire-stale-workflows.sql`'s pattern for publishing a version and
moving holders. The platform holds every workflow by import
(`registry-run-right-at-import`), so its home and screens need no grant.

### Brand

A new table, `registry.tenant_brands`, one row per tenant (`tenant_id` primary
key), all fields nullable: `display_name`, `accent_color` (`^#[0-9a-f]{6}$`),
`logo` (bytea, ≤ 256KB), `logo_type` (SVG, PNG, WebP), `logo_sha256`,
`updated_at`, `updated_by` (no foreign key: a tenant-local admin, ADR 007, is not
in `registry.users`). Not new columns on `registry.tenants`, because
`Object::find` selects `*` and every tenant listing would carry the logo.

- **Accent rule** (ADR 008 decision 6): ≥ 4.5:1 against the light card; white
  text on it ≥ 4.5:1; a derived lighter variant ≥ 4.5:1 against the dark card.
  The accent sets `--color-primary` (fills, both schemes); the dark variant sets
  the link/text token in dark mode only.
- **SVG** is parsed with entity and network loading off and walked against an
  element and attribute allowlist; anything outside it is refused.
- **`/brand/logo/:sha`** is public, reads only this tenant's row, answers 404 for
  any sha that is not its current logo, and sends a strict CSP with `sandbox`.
  The `after_dispatch` hook sets the shared CSP only when a response has none
  (a one-line amendment to ADR 001).
- **`brand` helper**: the request tenant's brand, cached per request. Layouts
  read only the helper. `/admin/brand` edits it (admin only).
- Every hard-coded "Tiny Art Empire" reads the helper; the platform's display
  name is set as data.

### One shell

`layouts/app.html.ep` replaces `dashboard`, `default` and `teacher`; `workflow`
extends it. Under 768px a bar of at most 56px (brand, Menu button); the sheet is a
`<dialog>` listing the viewer's home menu; from 768px the groups are dropdowns.
"Powered by Registry" in the footer on tenant hosts. `require_*` refusals render
`errors/forbidden` in the shell for browser requests; JSON and HTMX answers are
unchanged.

### Mobile-first CSS

A "Page shell" section in `app.css`, base-first with min-width layers at 768px
and 1280px, tokens only. Templates moving to the shell swap section-13 helper
classes in the same PR; `t/unit/no-utility-classes.t` keeps moved templates clean;
section 13 is deleted once unused. `.hidden` (section 14, toggled by scripts)
stays.

### Removals

- `%HOME` in `Auth.pm` (replaced by home resolution).
- The hard-coded link lists in `layouts/dashboard.html.ep` and
  `platform/_nav.html.ep`.
- `layouts/teacher.html.ep` (no callers).
- The `instructor` checks in Messages and `started_by`.
- Background workflows (`attendance-check`, `entitlement-stripe-move`) answer 404
  in a browser.

## Sequence

1. Brand.
2. Guard predicates, `requires_holding`, the fragment hook, `may_start_workflow`.
3. Homes, thin page workflows, the Solo version that grants them, and sign-in
   landing on homes.
4. The shell, the 403 page, and moving every template onto it.
5. Students on the family home.
6. The coverage test and the missing tenant-host journeys.

Each step is its own PR, merged with a merge commit.

## Constraints

- 100% test pass rate, no skips. No mocks of Registry's own code.
- No SQL outside `lib/Registry/DAO/`.
- Migrations expand only; tenant data changes go through data migrations with
  verify scripts that check the data.
- Design-system classes and tokens only.
- User-facing text says "tenant", never "studio" for the customer organisation.

## Testing

- **Homes:** for each default home, on a tenant that accepted the new Solo and on
  the platform, the right person lands on it; every rendered menu entry starts
  (no 403, no 5xx); finishing an entry returns home. A tenant that edits its copy
  of a home's menu sees its own menu, and a later default-menu migration leaves
  it alone.
- **Pages as workflows:** each thin page workflow's roles match its page's guard
  (a test requests the embedded page as each role the workflow admits).
- **Brand:** accent rule at its boundaries; SVG refusals; logo route headers and
  cross-tenant 404s; a tenant-local admin can save.
- **Shell (Playwright):** at 375px for each persona, bar ≤ 56px, Menu opens and
  closes with focus handled, every menu link answers below 400, zero overflow at
  four widths.
- **Coverage:** every workflow and page route has a tagged journey that visits it,
  or a listed exclusion with a reason.

## Left to the builder

- Menu groups and labels in the defaults, within the "tenant, not studio" rule.
- The panels each default home embeds, from the fragments that exist.
- Whether the sheet is a `<dialog>` or a disclosure, if focus and `aria-expanded`
  are right.
