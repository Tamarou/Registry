# ABOUTME: Architecture Decision Record for how a tenant shapes its own UI and whose brand a page shows.
# ABOUTME: Records perigrin's rulings from the 2026-12-14 UX audit: tenant-configured homes from existing primitives, host brand, one mobile shell.

# ADR 008: Tenant-Configured Navigation and Brand

**Status:** Proposed (revised 2026-12-14 after round 2 of the plan's assessment; to be assessed before the plan)

**Date:** 2026-12-14

**Asked:** the UX audit of 2026-12-14
(https://claude.ai/artifact/CK72WQkfbtRyFwCjru21Pe). perigrin's principle: "the
UX is driven by each tenant's needs, not one menu for everyone." His later
rulings: the UI is configurable by each tenant, "not hard coded into specific
types"; the existing primitives are mostly right; single-step workflows serve
as dashboards and can serve as menus; existing pages embed in other pages
through HTMX.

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
  template, `roles`, run rights, HTMX panels, and callcc into other workflows.
- **callcc returns**: a continuation that completes redirects to its parent
  run's step, single-step parents included (`Controller/Workflows.pm`).
- **Workflows, steps (with `metadata`) and templates are tenant data**: registry
  holds the defaults, each tenant schema gets copies, a tenant may edit its own,
  and unedited template copies are refreshed (workflow copies are not
  refreshed; a held copy is the tenant's).
- **HTMX fragments**: a page requested by HTMX renders without its layout, so it
  can be embedded in another page.

## Decisions

1. **A tenant's UI is its own configured homes.** No tenant kinds, no
   hard-coded menu, no new tables.
   - A **home** is a single-step workflow. Its step's `metadata` names the roles
     it is home for (`home_for`) and lists its **menu**: entries naming other
     workflows, with labels and groups.
   - Its template lays out the page, embedding existing pages as HTMX panels.
   - Sign-in lands each person on the first home their tenant has for their
     role that they may start. A tenant changes its UI by editing its copies
     of these workflows and templates, as it edits templates today.
   - Registry ships default homes (a tenant admin home, a staff home, a family
     home, and the platform's own home). A tenant's copies are its own: a
     changed default reaches a tenant only through a data migration that
     updates copies still equal to the previous default, so an edited copy is
     never overwritten.
2. **Everything in a menu is a workflow.** An existing page that is not a
   workflow (people, payments, messages, the platform screens) is reached
   through a thin single-step workflow whose template embeds that page by
   HTMX. One primitive carries roles, run rights, tenant configuration and the
   way back.
3. **A shown link cannot refuse.** The nav shows a menu entry only when the
   run gate would admit this person to start it: the same check, asked without
   rendering. Configuration can hide or arrange; it cannot grant.
4. **The way back is callcc.** A menu entry opens as a continuation of the
   viewer's home run, so finishing a task returns home.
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

- **Adding a page means adding a workflow** (or a thin one around an existing
  page) and naming it in a home's menu. The planned route-coverage test asks
  every workflow and page for a journey or a listed exclusion.
- **New default workflows need run rights for tenants.** Under ADR 004 a
  tenant reaches a workflow through a platform offer that grants it, so the
  thin page workflows and the default homes ship in a new Solo version.
  The platform's own home is not in Solo; the platform holds it by import.
- **Guards are split** into a predicate and its 403, so the nav, the run gate
  and the route agree.
- **Operator-only workflows are declared** with `requires_holding`, enforced by
  the run gate.
- **Tenant copies are data.** Removed layouts reach tenants through template
  refresh and a data migration; a home's changed defaults reach them only
  through a data migration that leaves edited copies alone.
- **No per-tenant theming beyond the three brand fields.**

## Revisit when

- A tenant needs a UI arrangement a home's menu and template cannot express.
- A tenant needs more brand control than name, logo and accent.
- A real teacher-only role is wanted.
