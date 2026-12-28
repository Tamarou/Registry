# ABOUTME: Architecture Decision Record for how a tenant shapes its own UI and whose brand a page shows.
# ABOUTME: Records perigrin's rulings from the 2026-12-14 UX audit: operator-configured homes and landing pages from existing primitives, host brand, one mobile shell.

# ADR 008: Tenant-Configured Navigation and Brand

**Status:** Accepted 2026-12-14, at revision `aa9ef01`, through crochet:assess (converged in round 8). Minute: `docs/assessments/008-tenant-driven-navigation-and-brand.md`.

**Date:** 2026-12-14

**Asked:** the UX audit of 2026-12-14
(https://claude.ai/artifact/CK72WQkfbtRyFwCjru21Pe).

**perigrin's rulings** (2026-12-14, his words where quoted):
- "the UX is driven by each tenant's needs, not one menu for everyone";
- the UI is configurable for the tenants, "not hard coded into specific types";
- the existing primitives "are mostly ok";
- "single step workflows as Dashboards ... we can design menus that way as well";
- "embedding pages in other pages should be straightforward" with HTMX;
- for now the operator configures each tenant's UI;
- "the landing page for a workflow [is] the thin page for it";
- the amended accent rule (decision 6) and brand by host (decision 5).

Everything else here is the author's design built on those rulings, accepted
through the assessment.

Design: `docs/superpowers/specs/2026-12-14-tenant-driven-navigation-and-brand-design.md`.
Plan: `docs/superpowers/plans/2026-12-14-tenant-driven-navigation-and-brand.md`.

---

## Context

The audit crawled 260 pages on a real tenant host, as every role:

- One `role` check in `layouts/dashboard.html.ep` chose the links. Staff saw two
  links that answer 403, and the platform admin got a studio's whole menu.
- Sign-in sends each role to a hard-coded page (`%HOME` in
  `lib/Registry/Controller/Auth.pm`).
- The admin menu was 450px tall and sticky on an 812px phone.
- Workflow steps, messages and sign-in had no way onward or back.
- Every signed-in page said "Tiny Art Empire", even on a tenant's own host.

The first version of this ADR answered the first two points by computing the nav
from a fixed list of items, filtered by role and run right. The assessment
showed why that fails: the platform tenant holds the run right to every default
workflow (it owns and publishes them), so a nav computed from rights cannot tell
Alex's business from a tenant's. Any rule that sorts tenants into kinds hard-codes
what a tenant is.

The primitives needed already exist:

- A **single-step workflow is a page**. `admin-dashboard` is one: its own
  template, `roles`, run rights and HTMX panels. (`program-setup`'s overview is
  the single-step page that opens other workflows by callcc.)
- **callcc returns**: a continuation that completes redirects to its parent
  run's step, single-step parents included (`Controller/Workflows.pm`).
- **A workflow's landing page creates no run**: a workflow with a
  `<slug>/index` template answers `GET /<slug>` by rendering that page, and a run
  (and its metering event) starts only when the person acts on it
  (`Controller/Workflows.pm`, the index path; `user-creation` and
  `tenant-signup` work this way).
- **Workflows and their steps (with `metadata`) are per-tenant data**:
  registry holds the defaults and each tenant schema gets a copy of each
  workflow it is granted (`copy_workflow`); workflow copies are not refreshed.
  A template reaches a tenant only when it is linked to a step of a copied
  workflow, and whether it is linked depends on import order, so a tenant
  may or may not hold a row for a given template; with none it renders the
  file. Layouts are never linked to a step, so no tenant holds a layout row. Tenants cannot edit
  either: saving a template is operator-only, because `.ep` compiles as Perl
  on the server (`WorkflowSteps/TemplateEditor.pm`, commit `f29d4ef`), and
  nothing edits a held workflow's step metadata.
- **HTMX fragments**: a workflow step requested by HTMX renders without its
  layout only when its template uses `% layout` (`lib/Registry.pm:183-190`
  wraps that helper). A step template that uses `% extends`, and every page
  outside a workflow, still returns its full layout.

## Decisions

1. **A tenant's UI is its own configured homes.** No tenant kinds, no
   hard-coded menu, no new tables.
   - A **home** is a single-step workflow. Its step's `metadata` names the roles
     it is home for (`home_for`) and lists its **menu**: entries naming other
     workflows, with labels and groups.
   - Its page lays out the home, embedding other workflows' landing pages and
     existing fragment routes as HTMX panels. Making a landing page render as
     a fragment is part of this work.
   - Sign-in lands each person on the first home their tenant has for their
     role that they may start.
   - **Who configures:** for now, the platform operator, per tenant, through
     operator-only tools or data migrations. Tenant admins do not edit
     templates, step classes, `roles` or `requires_holding`. A tenant-facing
     editor, if one comes, edits only menu data (which of the tenant's
     workflows to list, labels, groups, order), never code or authority.
   - Registry ships default homes (a tenant admin home, a staff home, a family
     home, and the platform's own home). A tenant's copies are its own: a
     changed default reaches a tenant only through a data migration that
     updates copies still equal to the previous default, so an edited copy is
     never overwritten.
2. **Every menu entry is a plain link to a workflow.** An entry links to
   `/<slug>`.
   - A workflow that is a **task** starts its run there, as it does today.
   - A workflow that is a **page** has a landing page (an `index` template),
     so following the link creates no run. An existing page becomes the
     landing page of a workflow: of the workflow it already fronts where one
     exists (people is `user-creation`'s), otherwise of a thin single-step
     workflow whose landing page is that page ("the landing page for a
     workflow [is] the thin page for it"). Its old route redirects there.
3. **One gate, and configuration cannot grant.** A menu entry is shown only
   when the run gate would admit this person to that workflow (to its landing
   page, or to start it):
   the same check, asked without rendering. Menu data names workflows,
   labels, groups and order, so configuration can hide or arrange and cannot
   grant.
   - The run gate reads the workflow row in the request tenant's own schema,
     and a tenant admin can author a row (`workflow-creation`). So the gate is
     enough only for a page whose authority is the tenant's own.
   - A page whose authority is not the tenant's (the platform's screens,
     anything that reads across tenants) keeps a check no tenant row can
     supply, in the code that produces the page and told who is asking: its
     landing page's data as well as its step (a landing `GET` runs no step),
     and its route while it has one. This extends `f29d4ef`'s rule ("the
     check is in the step, so it holds if the step is composed into another
     workflow") to the landing page.
   - So a tenant-authored workflow under the same slug gains nothing, and slugs
     are not made to mean anything (ADR 004(b): slug matching against
     registry decides nothing). Today a shipped landing page renders for
     whoever reaches it, including through such a workflow; closing that is
     part of this work.
   - *Note (2026-12-16, #566):* the primary control is the shipped template's
     declaration, `% page_requires('<guard>')` on its first line, backed by the
     code list `Registry::Guard::%PAGE_AUTHORITY`, which the renderer and the run
     gate ask whatever row or stored copy is served; the step's own check is data
     protection behind it.
4. **The way back.** The shell's home link is always the way back, and a
   finished task returns the person to their home. A run started by callcc
   returns to its parent, as today; a run that completes with no
   continuation redirects to the person's home instead of answering a bare
   `201 DONE`.
5. **The host decides whose brand a page shows.** On a tenant's host every
   page carries that tenant's brand, with a small "Powered by Registry" credit.
   The platform host carries the platform tenant's brand through the same
   fields.
6. **A brand is a display name, a logo and one accent colour.** Unset fields
   fall back to the tenant's `name` and the design system's palette.
   - The accent must reach 4.5:1 against the light card and carry white text at
     4.5:1; it fills buttons in both schemes.
   - A lighter variant is derived for dark mode, must reach 4.5:1 against the
     dark card, and is used only for text and links there (amended during
     assessment: one colour cannot pass against both cards, and the dark
     variant cannot carry white text).
   - The logo is stored in the database: SVG (cleaned) or PNG/WebP, at most
     256KB, served under a content-hash URL with its own strict CSP.
   - The brand is kept in its own table, `registry.tenant_brands`, so logo bytes
     are not read by every `SELECT *` over `registry.tenants`.
7. **One page shell for every audience**, mobile first.
   - Under 768px: a slim top bar and a Menu button that opens a full-screen
     sheet of the viewer's home menu.
   - From 768px: the same menu as top-bar dropdowns.
   - A refusal renders a styled 403 in the shell.
8. **CSS is mobile-first, retired by layers.** The shell and its components are
   written base-first; a template moving to the shell drops the helper classes
   (`app.css` section 13) in the same change; the helpers are deleted once
   unused.
9. **A teacher is staff.** There is no `instructor` role; the code that tested
   for one is removed.
10. **Students get the family home**, limited to bookings they hold themselves.

## Consequences

- **Adding a page means adding a workflow with a landing page**, or giving an
  existing workflow one, and naming it in a home's menu. The planned route-coverage test asks
  every workflow and page for a journey or a listed exclusion.
- **New default workflows need run rights for tenants.** Under ADR 004 a
  tenant reaches a workflow through a platform offer that grants it, so any
  new workflow a default home lists (the new homes themselves included) ships
  in a new Solo version.
  The platform's own home is not in Solo; the platform holds it by import.
- **Guards are split** into a predicate and its 403, so the nav and the run
  gate ask one question.
- **Operator-only workflows are declared** with `requires_holding`, enforced by
  the run gate, and keep their own check in the code that produces their pages
  (decision 3).
- **Tenant copies are data the operator changes.** A home's changed defaults
  (step metadata) reach tenants only through a data migration that leaves
  operator-edited copies alone. A tenant that needs its own template row is
  given one by the operator; tenants hold no layout rows, so a removed layout
  is removed from the files and registry's row only.
- **No per-tenant theming beyond the three brand fields.**

## Erratum (2026-12-14, after acceptance)

Wording only; no decision changed. Two stale lines from before acceptance were
corrected (the header's "open to the assessment", and the Consequences line
that still placed operator-only checks "in their steps", narrower than
decision 3), as residuals H13, N5 and H4/J8/L9/M10/F5 in the minute record.
The Design and Plan documents linked above are being revised to match this
decision.

## Amendment (2026-12-15): pages on held workflows, the rest as home panels

Asked while revising the plan: a new tenant workflow needs a run right, and
under ADR 004 a new right means a new Solo version and moving its holders,
a rule ADR 004 left undecided. Pages were first moved onto workflows tenants
already hold (people on `user-creation`, payments on `offer-publishing`, the
admin and staff home on `admin-dashboard`, the family home on the
storefront). Four pages had no held workflow to front: domains, connected
apps, brand and messages. Offered thin workflows (a new Solo version) or
leaving them as routes reached from home panels (no new workflow), perigrin
ruled:

Ruling: routes reached from home panels.
Source: "Option 2" (this session, 2026-12-15).

Decision 2 is amended: an existing page becomes a workflow's landing page
when a menu lists it. A page no menu lists may stay a route, reached from a
panel on a home (decision 1 already lets homes embed existing fragment
routes), and keeps its route guard. The menu still names only workflows.

Consequences: this work adds no tenant workflow, so it publishes no Solo
version; the "new default workflows need run rights" consequence applies to
any later one. A route-only page still needs a journey or a listed exclusion
in the route-coverage test.

## Revisit when

- A tenant needs a UI arrangement a home's menu and template cannot express.
- A tenant needs more brand control than name, logo and accent.
- A real teacher-only role is wanted.

## Amendment, 2026-12-26: templates come from files only

What this decision says of template rows no longer holds. No page, layout or
partial is read from the database, no tenant is given a template row, and the
template editor is gone. The step metadata, homes and menus are as described.
See [Templates](../architecture/templates.md).

## Amendment, 2026-12-28: a tenant's admin edits pages in Markdown

This decision says that only the operator may change a template. That holds for `.ep`
files, which are Perl. A page in Markdown cannot run code, and the admin of a tenant
changes it in the page editor, for that tenant alone. perigrin approved this on
2026-12-23 with [the design](../superpowers/specs/2026-12-23-markdown-pages-design.md).
What the admin saves is kept in the tenant's own schema
([ADR 009](009-a-tenant-can-leave.md)). Homes and menus are still the operator's.
