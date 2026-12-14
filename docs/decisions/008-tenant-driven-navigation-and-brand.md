# ABOUTME: Architecture Decision Record for how Registry decides what nav a person sees and whose brand a page shows.
# ABOUTME: Records perigrin's rulings from the 2026-12-14 UX audit: computed nav, host-chosen brand, one shell, mobile first.

# ADR 008: Tenant-Driven Navigation and Brand

**Status:** Accepted

**Date:** 2026-12-14

**Asked:** the UX audit of 2026-12-14
(https://claude.ai/artifact/CK72WQkfbtRyFwCjru21Pe). perigrin's principle: "the
UX is driven by each tenant's needs, not one menu for everyone." The rulings
below are his answers to the audit's open questions.

Design: `docs/superpowers/specs/2026-12-14-tenant-driven-navigation-and-brand-design.md`.
Plan: `docs/superpowers/plans/2026-12-14-tenant-driven-navigation-and-brand.md`.

---

## Context

The audit crawled 260 pages on a real tenant host, as every role:

- One `role` check in `layouts/dashboard.html.ep` chose the links. Staff saw two
  links that answer 403, and the platform admin got the studio's whole menu.
- The admin menu was 450px tall and sticky on an 812px phone.
- Workflow steps, messages and sign-in had no way onward or back.
- Every signed-in page said "Tiny Art Empire", even on a tenant's own host.
  `registry.tenants` had nothing to brand with but `name`.
- `app.css` was desktop-first, and carried the Tailwind-style helpers the design
  system forbids.

## Decisions

1. **The nav is computed, never written per role.**
   - An item shows only if following it would succeed for this person, in this
     tenant: the same predicate its route's guard uses. For a workflow, that is
     the workflow's `roles`, `Workflow->can_run`, and any `requires_holding`
     right the tenant must hold.
   - `Registry::Navigation` holds the one list of items. Templates render it;
     they never list links.
   - A link that 403s is a bug, and a test catches it.
2. **The host decides whose brand a page shows.**
   - On a tenant's host, every page carries that tenant's brand, with a small
     "Powered by Registry" credit.
   - The platform host carries the platform tenant's brand, through the same
     fields. There is no special case for the platform.
3. **A brand is a display name, a logo and one accent colour.** Unset fields
   fall back to the tenant's `name` and the design system's palette.
   - The accent replaces the primary token. It must reach 4.5:1 against the
     light card and carry white text at 4.5:1. A lighter variant for dark mode
     is derived and must reach 4.5:1 against the dark card. (Amended
     2026-12-14 during assessment: the first rule, 4.5:1 against both cards,
     has no solution, because the two cards are about 19:1 apart.)
   - The logo is stored in the database: SVG (cleaned) or PNG/WebP, at most
     256KB. It is served under a content-hash URL.
   - The brand is kept in its own table, `registry.tenant_brands`, so that the
     logo bytes are not read by every `SELECT *` over `registry.tenants`.
4. **One page shell for every audience.**
   - Under 768px: a slim top bar and a Menu button that opens a full-screen
     sheet of grouped sections.
   - From 768px: the same groups as top-bar dropdowns.
   - Parents and students use the same shell with their own short list.
   - Workflows add a back link to where the run started.
   - A refusal renders a styled 403 in the shell.
5. **The nav links the newer setup workflows.** session-setup, the in-studio
   flows and offer-publishing are linked, each only when the tenant can run it.
   program-creation, program-type-management, program-location-assignment and
   program-setup leave the nav, and their removal is a separate issue.
6. **CSS is mobile-first, retired by layers.**
   - The shell and its components are written base-first, with min-width layers
     at 768px and 1280px.
   - A template moving to the shell drops the helper classes in the same change,
     and a test keeps moved templates clean.
   - The helper classes are deleted once no template uses them.
7. **A teacher is staff.**
   - There is no `instructor` role. `check_tenant_user_role` never allowed one,
     and the code that tested for it is removed.
   - Staff who teach see Today first. That is decided by their event
     assignments, and grants nothing.
8. **Students get the family surface:** the parent dashboard, limited to their
   own bookings, plus their own messages.

## Consequences

- **Adding a page means adding a nav item.** It needs a guard predicate, and a
  route-coverage test (planned) requires a Playwright journey or a listed
  exclusion for it.
- **Guards are split.** Each `require_*` helper becomes a predicate plus its 403,
  so the nav and the route cannot disagree.
- **Operator-only workflows are declared, not inferred.** A workflow that crosses
  tenants carries `requires_holding` in its YAML, and the run gate enforces it as
  well as the nav.
- **Tenant copies of removed layouts are deleted.** Templates are also stored in
  tenant schemas, so a removed layout needs a data migration.
- **No per-tenant theming beyond the three brand fields.** Fonts, secondary
  colours and dark-theme overrides stay the platform's.

## Revisit when

- A tenant needs more brand control than name, logo and accent.
- A real teacher-only role is wanted, with less access than staff.
- A nav item needs a visibility rule that no route guard or workflow field can
  express. That means the item belongs behind a new guard, not a template
  condition.
