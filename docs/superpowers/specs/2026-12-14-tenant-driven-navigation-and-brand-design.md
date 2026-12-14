# Tenant-driven navigation and brand, mobile first

Draft for perigrin's approval, 2026-12-14. The decisions recorded below are the answers
perigrin gave during the UX audit; nothing is implemented until this spec is approved.

Audit: https://claude.ai/artifact/CK72WQkfbtRyFwCjru21Pe (260 pages crawled on a real
tenant host as admin, staff, student, parent, anonymous and the platform admin, plus
the morgan, lifecycle, tenant-team, admin-dashboard and parent-dashboard journeys at
four widths).

## Intent

The UX is driven by each tenant's needs, not one menu for everyone. The platform tenant
runs the platform (tenants, revenue, usage, settings, runbook, jobs) and needs no
program setup or attendance links; a tenant that runs programs does. Navigation comes
from what the tenant actually does (its role on the platform, the rights it holds, the
workflows it can run), then the person's role within it.

Today none of that is true:

- One `$role` check in `layouts/dashboard.html.ep` picks the links. Admin and staff get
  the same 11, so staff see Payments and Templates, which answer 403. The platform admin
  gets the full studio set on `/admin/*`.
- The nav is 412-450px tall and sticky on an 812px phone, leaving about 360px for content.
- The workflow layout (95 step templates) and the default layout (messages, waitlist,
  API keys, sign-in, platform pages) have no way onward or back.
- Every signed-in page says TINY ART EMPIRE, even on a tenant's own host;
  `registry.tenants` has only `name`.
- `require_role` answers a bare, unstyled `Forbidden`.
- `app.css` is desktop-first (five max-width queries in 3,006 lines) and defines
  Tailwind-named helpers (`text-sm`, `mb-4`, `p-4` ... with `!important`) that the
  design system forbids; templates use them about 90 times.

## Goals

- A brand per tenant: display name, logo, one accent colour, with the current design
  system as the fallback for anything unset.
- Every page on a tenant host shows that tenant's brand, with a small "Powered by
  Registry" footer credit. The platform host shows the platform tenant's brand through
  the same fields; there is no special case for the platform.
- One page shell for every signed-in audience: a slim top bar (brand, Menu button) under
  768px that opens a full-screen sheet of grouped sections; at 768px and up the same
  groups as a top bar with dropdowns. Parents and students use the same shell with
  their own short list.
- The items in that nav are computed, never hard-coded per role: an item shows only if
  following it would succeed for this person in this tenant. No nav link can 403.
- Every workflow step and every default-layout page has a way back: the shell's nav,
  and on workflow pages a "Back to <where the run started>" link.
- A styled 403 page in the shell that says what was refused and links home.
- Mobile-first CSS for the shell and the components it uses, and the helper classes
  retired template by template.

## Non-goals

- A theme editor beyond the three brand fields. No per-tenant fonts, no secondary or
  background colours.
- A bottom tab bar or any second nav pattern.
- Redesigning the content of individual pages beyond the shell, the overflow and radio
  layout bugs the audit found, and the helper-class swap on templates that move.
- Removing the older program-* workflows. They leave the nav (below), and their removal
  is a separate issue.
- New roles. There is no `instructor` role (see Decisions).

## Decisions (perigrin, 2026-12-14)

Recorded as `docs/decisions/008-tenant-driven-navigation-and-brand.md`; the ADR is the
record of what was decided, this spec of how it is built.

| Question | Answer |
|---|---|
| What a tenant brand is | Display name, uploaded logo, one accent colour. The accent replaces the primary design token, after a contrast check; everything else stays vaporwave. |
| Whose brand a page shows | The host decides. Tenant host: the tenant's brand plus "Powered by Registry". Platform host: the platform tenant's own brand fields. |
| Staff/admin nav on a phone | A top bar with a Menu button opening a grouped full-screen sheet; dropdowns at 768px and up. |
| Parent nav | The same shell and pattern, with the parent list. |
| Which setup flows the nav links | The newer ones (session-setup, in-studio-class-setup, in-studio-schedule, offer-publishing), each only when the tenant can run it. The older program-creation, program-type-management, program-location-assignment and program-setup leave the nav and get a removal issue; no journeys are written for them. |
| CSS approach | Mobile-first layers for the shell and its components. Each template moving to the shell swaps its helper classes in the same PR; a test stops moved templates regressing; the helpers are deleted once unused. |
| Instructor | A teacher is staff. Remove the dead `instructor` checks (Messages controller, `started_by`). Staff who teach see Today first, chosen from their assignments (`events.teacher_id`), not from a role. |
| Logo storage | Bytes in the database, one brand row per tenant, served at `/brand/logo` under a content-hash URL with long cache headers. SVG (sanitised) or PNG/WebP, at most 256KB. |
| Students | The parent shell and dashboard, scoped to their own bookings; Messages opens to students. Route role checks change; the schema does not. |

## Design

### Brand

A new table, `registry.tenant_brands`, one row per tenant (`tenant_id` primary key),
all fields nullable. Not new columns on `registry.tenants`: `Registry::DAO::Object::find`
selects `*` and hands every column to `new`, and Object::Pad refuses parameters a class
does not declare, so a column added there breaks `Tenant->find` in the release still
serving while the migration deploys. Every tenant listing would also carry logo bytes.

- `display_name text`. Falls back to `tenants.name`.
- `logo bytea`, `logo_type text` (CHECK in `image/svg+xml`, `image/png`, `image/webp`),
  `logo_sha256 text`.
- `accent_color text` (CHECK `^#[0-9a-f]{6}$`).

The verify script checks that the table and its CHECKs exist and that no row violates the CHECKs.

`Registry::DAO::Tenant` gains `brand` (a plain hash: display name, logo URL or undef,
accent or undef) and `set_brand`. `set_brand` refuses an accent whose contrast against
the light and dark card backgrounds (`--card-bg` in `theme.css`) is below 4.5:1, and an
SVG that fails sanitising (no `script`, `foreignObject`, event-handler attributes, or
external `href`). The sanitiser lives with the DAO, not in a controller.

A `brand` helper resolves the current host's tenant once per request and returns
`Tenant->brand`. Layouts read only the helper. When `accent_color` is set, the shell
emits one inline `<style>` that sets `--color-primary` (and the tokens derived from it,
listed in `theme.css`: `--color-primary-hover`, `-light`, `-dark`) on `:root` for
both schemes. The CSP's `style-src` already allows `'unsafe-inline'`, so no CSP change
is needed; the value is emitted only after the DAO's CHECK and contrast validation.

`GET /brand/logo/:sha` serves the bytes with `Content-Type` from `logo_type`,
`Cache-Control: public, max-age=31536000, immutable`, and
`Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'` for SVG. A
stale hash redirects to the current one.

Brand editing is one admin-only screen, `/admin/brand`, in the Settings group. On the
platform tenant the same screen sets the platform's own brand.

Every hard-coded "Tiny Art Empire" in `layouts/*`, `index.html.ep`,
`registry-storefront/landing.html.ep` and the tenant-signup templates reads the brand
helper instead. Marketing copy that is about the platform product stays on the platform
host, reading the platform tenant's display name.

### Navigation is computed

A single declarative list, `Registry::Navigation` (lib/Registry/Navigation.pm), names
every possible item: group, label, target, and what it needs. A target is either a
workflow slug or a route name.

```perl
# shape, not final code
{ group => 'Programs', label => 'Sessions',      workflow => 'session-setup' },
{ group => 'Programs', label => 'Classes',       workflow => 'in-studio-class-setup' },
{ group => 'Today',    label => 'Day view',      workflow => 'in-studio-day-view' },
{ group => 'Money',    label => 'Payments',      route    => 'admin_billing' },
{ group => 'Platform', label => 'Tenants',       route    => 'platform_tenants' },
```

Visibility is asked of the same data the guards already use, so a shown link cannot
refuse:

- **Workflow item:** the tenant's own workflow row exists and is enabled, the person's
  tenant role is in its `roles` (or it is `public`), and `Workflow->can_run` says yes for
  this tenant. A workflow that needs a right the tenant must hold (the operator right
  for `platform-fee-refund-exception`) declares it in its YAML as
  `requires_holding: operator`; the import stores it (expand migration: nullable
  `requires_holding text` on each schema's `workflows`), and visibility also asks
  `Tenant->holds`. The run guard asks the same, which closes the audit's finding that a
  studio admin can open the operator-only flow's first step.
- **Route item:** each route item names the guard its route uses (`require_role` with
  its roles, `require_platform_admin`, `require_operator`), and visibility calls that
  guard's non-rendering predicate. Each guard is split into a predicate that only
  answers, and the existing helper that renders 403. One rule, two callers.

`Registry::Navigation->for($c)` returns the visible groups in order, and the result is
cached on the stash for the request. It contains no SQL; every question goes through
DAO methods (`t/unit/no-sql-outside-dao.t` holds).

What this yields with today's data (checked against the audit crawl):

| Group / item | Platform admin | Tenant admin | Tenant staff | Parent, student |
|---|---|---|---|---|
| Platform: Tenants, Revenue, Usage, Runbook, Settings, Jobs | yes | | | |
| Platform: Return a platform fee | yes (holds operator) | | | |
| Today: Day view, Attendance, Make-up bookings | if it runs sessions | yes | yes | |
| Programs: Sessions, Classes, Schedule, Offers | if it runs sessions | when it can run them | Day view only (others are admin-only) | |
| Requests to decide | | yes | | |
| People: People, Add a user | yes | yes | yes | |
| Money: Payments | yes | yes | | |
| Settings: Brand, Domains, Templates, Connected apps | yes | yes | Connected apps | |
| Messages | | yes | yes | yes |
| Home, Book, Waitlist, Account | | | | yes |

The platform tenant gets studio items only if it can run those workflows. Today every
tenant receives a copy of every registry workflow, so part of this work is making the
platform tenant's granted set (`Tenant->_granted_workflows`) reflect what it actually
offers. Whether the platform tenant also runs programs is a data question, not a code
branch.

Staff who are the `teacher_id` of any event in the next 14 days get the Today group
first in the sheet and are sent to Today on sign-in. This is ordering only; it grants
nothing.

### One shell

`layouts/app.html.ep` replaces `dashboard`, `default` (for signed-in pages) and
`teacher`. It holds the head, theme script, CSRF injector and HTMX setup that the four
layouts duplicate today.

- **Under 768px:** a top bar about 56px tall, not sticky past the bar itself, with the
  brand (logo or display name), the person's initial, and a Menu button. The button
  opens a full-screen sheet (`<dialog>`, focus-trapped, closes on Escape and on
  navigation) listing the groups. The current page is marked `aria-current="page"`.
- **768px and up:** the same groups as top-bar buttons with dropdown panels, and the
  theme toggle and account in the bar.
- **Footer:** "Powered by Registry" on tenant hosts only.

`layouts/workflow.html.ep` extends the shell. Above the step it adds a "Back to …" link
to the run's starting page: the referrer path stored on the run when it started,
falling back to the person's home (the first item of their nav). Progress stays as it
is.

Anonymous pages (storefront, sign-in, tenant signup, checkout) use the shell without
the Menu: the brand plus a Sign in link. Sign-in on a tenant host therefore shows the
tenant.

The platform pages move into the shell and lose `platform/_nav.html.ep`;
`t/security/platform-nav.t` changes to assert the shell shows the Platform group on
every platform route. Minion::Admin's pages cannot carry the shell; the Platform group
links to them, as today.

`require_role`, `require_platform_admin` and `require_operator` render
`errors/forbidden.html.ep` in the shell for browser requests: what was refused, and a
link to the person's home. JSON and HTMX answers are unchanged.

### Mobile-first CSS

- A new section of `app.css`, "Shell", holds the shell, top bar, sheet, dropdowns,
  footer and 403 page. It is written base-first, with `@media (min-width: 768px)` and
  `(min-width: 1280px)` layers only, using `theme.css` tokens and design-system classes.
- The old `.dashboard-nav*`, `.workflow-nav` and `.teacher-*` rules are deleted when
  their last template moves.
- Each template that moves to the shell swaps its helper classes (`text-sm`, `mb-*`,
  `mt-*`, `p-*`, `hidden`, `text-center`, ...) for design-system classes or semantic
  ones in the same PR. `t/unit/no-utility-classes.t` lists the templates already moved
  and fails if any of them uses a helper class. Its list only grows; when it covers
  every template, the helper definitions are deleted from `app.css`.
- `docs/design-system.md` gains a "Page shell" section describing the top bar, the
  sheet, breakpoints and brand tokens.
- The two layout bugs the audit found are fixed in passing: `overflow-wrap: anywhere`
  on `/admin/connections`' URL (173px overflow on a phone), and radio and checkbox
  labels in workflow fieldsets laid out inline.

### Removals

- The `instructor` branches in `Registry::Controller::Messages` and in `started_by`.
- The older program-* workflows' nav links (the workflows themselves stay until their
  removal issue).
- `layouts/teacher.html.ep` (no callers).
- `attendance-check` and `entitlement-stripe-move` are background workflows; a browser
  GET answers 404 rather than 500.

## Sequence

1. Brand: migration, DAO, `/brand/logo`, `/admin/brand`, brand helper; layouts read it.
2. Guard predicates and `Registry::Navigation`, with `requires_holding` on workflows.
3. The shell, the 403 page, the workflow back link, and moving every layout's templates
   onto it (the platform pages included), with the helper-class test.
4. Student and parent access changes (Messages, the parent dashboard scoped to the
   signed-in person).
5. The coverage test and the missing journeys (the follow-up already tracked): a Perl
   test that fails unless every `workflows/*.yml` and page GET route has a Playwright
   journey or a listed exclusion with a reason, then journeys on tenant hosts for each
   gap, calling `captureScreens`. It comes after 3 so the journeys drive the new nav.
   Every journey asserts that each nav link it sees answers 2xx/3xx for its persona, as
   the audit crawl did.

Each step is its own PR, merged with a merge commit.

## Constraints

- 100% test pass rate, no skips. No mocks of Registry's own code.
- No SQL outside `lib/Registry/DAO/`.
- Migrations expand only: all brand columns and `requires_holding` are nullable adds;
  nothing is dropped or renamed in these PRs.
- No Tailwind-style classes in new markup; design-system classes and tokens only.
- User-facing text says "tenant", never "studio". The signup button's "create studio"
  copy and "your studio is live" change with step 1.

## Testing

- DAO: `set_brand` accepts and refuses accents at the contrast boundary; the SVG
  sanitiser strips each forbidden construct; `brand` falls back field by field.
- Controller: `/brand/logo/:sha` serves headers and type and redirects a stale hash;
  `/admin/brand` is admin-only.
- Navigation: for each persona the audit used (platform admin, tenant admin, tenant
  staff, parent, student), `Registry::Navigation->for` returns exactly the expected
  items, and every returned target answers non-403 when requested as that persona.
- Playwright: on a tenant host at 375px the top bar is no taller than 64px; the sheet
  opens, traps focus and closes; every page in the journeys shows the tenant's display
  name; workflow steps show the back link; zero horizontal overflow at 375, 768, 1280
  and 1920.
- `t/unit/no-utility-classes.t` as described.

## Left to the builder

- Group names and item labels, within the "tenant, not studio" rule.
- Whether the sheet is a `<dialog>` or a disclosure, provided focus handling and
  `aria-expanded` are right.
- Exact derived tokens the accent overrides, provided the contrast check covers each.
