# Tenant-Driven Navigation and Brand Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Every signed-in page is navigable on a 375px phone and shows the tenant whose host it is. The nav is computed from what the tenant can do and what the person's role allows, so no link can 403.

**Decision:** `docs/decisions/008-tenant-driven-navigation-and-brand.md`. **Spec:** `docs/superpowers/specs/2026-12-14-tenant-driven-navigation-and-brand-design.md`. Audit evidence: https://claude.ai/artifact/CK72WQkfbtRyFwCjru21Pe.

**Architecture:** Five PRs, each off `main`, each merged with a merge commit before the next starts.

1. Brand storage and the brand helper.
2. Guard predicates and `Registry::Navigation`.
3. One page shell (`layouts/app`) replacing the four layouts, mobile-first.
4. Student and parent access.
5. The route/workflow coverage test and the missing tenant-host journeys.

Each PR leaves `main` green and shippable on its own. Nothing a later PR needs is stubbed in an earlier one.

**Tech Stack:** Perl 5.42 (pvm), Object::Pad, Mojolicious, Mojo::Pg, PostgreSQL, Sqitch, HTMX, Playwright, `prove`.

## Global Constraints

Every task implicitly includes these.

- **100% pass rate, pristine output.** No skips, no TODO tests, no new warnings. A failing test you did not expect is a stop-and-report, not a skip.
- **No mocks of Registry's own code.** Third-party HTTP (Stripe) only.
- **No SQL outside `lib/Registry/DAO/`.** That covers controllers, plugins, `Registry.pm`, `lib/Registry/Navigation.pm` and templates. `t/unit/no-sql-outside-dao.t` enforces it, and its allowlist may only shrink.
- **Migrations expand only.** New tables, nullable columns, functions and indexes. `t/database/migrations-expand-only.t` enforces it. Verify scripts check the data a change leaves, not just its structure (`deploy.verify` is on).
- **Test-only code lives in `t/lib/`.** Never add test hooks to production classes.
- **Design system only.** Use `theme.css` tokens and design-system classes. Add no new Tailwind-style helper (`text-sm`, `mb-4`, `p-4`, ...). See `docs/design-system.md`.
- **User-facing copy says "tenant", never "studio", for the customer organisation.** "In-studio" in the in-studio workflow names means a physical class, and stays.
- **Every new file starts with two `# ABOUTME: ` lines** (`%# ABOUTME:` in templates).
- **Perl style.** `use 5.42.0;` and `use Object::Pad;`, as `lib/Registry/DAO/Tenant.pm` does. Methods take no explicit `$self`. Use `isa`, not `ref eq`. Comments are evergreen.
- **Templates are also stored in the database.** `Mojolicious::Plugin::DBTemplates` serves a template from the request tenant's schema when the registry index knows its name, and that copy shadows the file. `Test::Registry::DB` does **not** import templates (the dump holds one `registry.templates` row), and Test::Mojo never fires `before_server_start`, where the app imports them (`lib/Registry.pm:986-991`). So controller tests render files from disk. A PR that changes a layout adds one test that imports templates (`Registry::DAO::Template->import_from_file` over `templates/`) and renders a page through the database copy. Deployment refreshes unedited tenant copies through `Template->refresh_tenant_copies` (`lib/Registry/DAO/Template.pm:157-177`, called from `lib/Registry/Command/template.pm:76-79`). Edited tenant copies are left alone, and Task 3.0 deals with them before any layout is removed.
- **Environment.** `PATH` comes from `pvm init` (the session's `.bashrc`), then:
  `EMAIL_SENDER_TRANSPORT=Test LANG=C.UTF-8 STRIPE_SECRET_KEY=ci_placeholder_not_a_stripe_key`.
  Add `PATH=/usr/lib/postgresql/16/bin:$PATH` where `initdb` is not on `PATH`. Never use a live Stripe key. `t/service/stripe-async-bug.t` needs live Stripe and fails in a sandbox; that is expected and is the only allowed failure.
- **Single test:** `carton exec prove -lv t/path/file.t`. **Wide run:** `carton exec prove -lr -j4 t/`, which is what CI runs (`.github/workflows/ci.yml`) and covers `t/css`, `t/frontend`, `t/priceops` and the other directories a narrower list misses. Every PR ends with the wide run.
- **Playwright:** `npx playwright test <spec> --project=chromium --trace off`. Set `PW_CHROMIUM_PATH=/opt/pw-browsers/chromium` in the cloud sandbox.
- **Commits.** End every commit message with the session's attribution lines. Push the branch; open a PR only when perigrin asks.

## Why the brand has its own table

`registry.tenant_brands` keeps the logo bytes out of `registry.tenants`. `Registry::DAO::Object::find` selects `*` (`lib/Registry/DAO/Object.pm:16-17`), so a logo column there would be read by every tenant listing: the fleet screen and the reconcilers. Unknown columns are not themselves a problem; Object::Pad 0.825 accepts undeclared named parameters, and `tenants.created_from_ip` already has no field.

## Accent ruling (perigrin, 2026-12-14, during assessment)

ADR 008's original rule, 4.5:1 against both card backgrounds, has no solution: the light and dark cards are about 19:1 apart. The replacement rule:

- The tenant picks one accent.
- It must reach 4.5:1 against the light card, and white text on it must reach 4.5:1, since buttons draw white text on the accent.
- A lighter variant for dark mode is derived in Perl and must reach 4.5:1 against the dark card.

Every derived token is therefore checked, not left to `color-mix()`.

## File Structure

| File | PR | Status |
|---|---|---|
| `sql/deploy/tenant-brands.sql`, `sql/revert/…`, `sql/verify/…` | 1 | new |
| `lib/Registry/DAO/TenantBrand.pm` | 1 | new |
| `lib/Registry/DAO/Tenant.pm` | 1 | `brand`, `set_brand` delegates |
| `lib/Registry/Brand/Svg.pm` | 1 | new: SVG sanitiser, pure Perl, no SQL |
| `lib/Registry/Brand/Contrast.pm` | 1 | new: WCAG contrast |
| `lib/Registry/Controller/Brand.pm` | 1 | new: `/brand/logo/:sha`, `/admin/brand` |
| `templates/admin/brand/index.html.ep` | 1 | new |
| `lib/Registry.pm` | 1-4 | `brand` helper, routes, guard split, student roles |
| `sql/deploy/workflow-requires-holding.sql` (+ revert, verify) | 2 | new |
| `lib/Registry/DAO/Workflow.pm` | 2 | `requires_holding` field and import |
| `workflows/platform-fee-refund-exception.yml` | 2 | `requires_holding: operator` |
| `lib/Registry/Navigation.pm` | 2 | new |
| `templates/layouts/app.html.ep` | 3 | new: the shell |
| `templates/layouts/_nav.html.ep`, `templates/errors/forbidden.html.ep` | 3 | new |
| `templates/layouts/{dashboard,default,teacher,workflow}.html.ep` | 3 | dashboard, default, teacher removed; workflow extends app |
| `templates/platform/_nav.html.ep` | 3 | removed |
| `public/css/app.css` | 3 | "Shell" section; old nav rules removed |
| `public/js/components/nav-sheet.js` | 3 | new |
| `t/unit/no-utility-classes.t` | 3 | new |
| `lib/Registry/Controller/Messages.pm`, `ParentDashboard.pm` | 4 | student access, `instructor` removed |
| `t/security/every-route-has-a-journey.t` | 5 | new |
| `t/playwright/*-journey.spec.js` for each gap | 5 | new |

---

## PR 1: Tenant brand

Branch: `claude/tenant-brand-<suffix>` from `main`.

### Task 1.1: The `tenant_brands` migration

**Files:** `sql/deploy/tenant-brands.sql`, `sql/revert/tenant-brands.sql`, `sql/verify/tenant-brands.sql`, `sql/sqitch.plan`

- [ ] **Step 1: Add the plan line** after the current last line of `sql/sqitch.plan`, requiring that change. Check `tail -n 1 sql/sqitch.plan` at the time of work; do not hard-code a name from this document.

```
tenant-brands [<last change>] <now> <name> <email> # A tenant's display name, logo and accent, shown on its own host
```

- [ ] **Step 2: Deploy script**

```sql
-- ABOUTME: A tenant's brand: display name, logo and accent colour, one row per tenant.
-- ABOUTME: Its own table so the logo bytes are not read by every SELECT * over registry.tenants.
BEGIN;
SET client_min_messages = 'warning';

CREATE TABLE registry.tenant_brands (
    tenant_id    uuid PRIMARY KEY REFERENCES registry.tenants (id) ON DELETE CASCADE,
    display_name text CHECK (display_name IS NULL OR length(btrim(display_name)) BETWEEN 1 AND 80),
    accent_color text CHECK (accent_color IS NULL OR accent_color ~ '^#[0-9a-f]{6}$'),
    logo         bytea CHECK (logo IS NULL OR octet_length(logo) <= 262144),
    logo_type    text CHECK (logo_type IS NULL OR logo_type IN ('image/svg+xml', 'image/png', 'image/webp')),
    logo_sha256  text CHECK (logo_sha256 IS NULL OR logo_sha256 ~ '^[0-9a-f]{64}$'),
    updated_at   timestamptz NOT NULL DEFAULT now(),
    updated_by   uuid,   -- no FK: a tenant-local admin (ADR 007) is not in registry.users
    CHECK ((logo IS NULL) = (logo_type IS NULL) AND (logo IS NULL) = (logo_sha256 IS NULL))
);

COMMIT;
```

- [ ] **Step 3: Revert** drops the table. **Verify** checks that the table and each CHECK exist, by selecting from `pg_constraint` for `registry.tenant_brands`. It also checks that no row breaks the logo-triple rule (`SELECT 1/(count(*) = 0)::int ... WHERE (logo IS NULL) <> (logo_type IS NULL)`), so verify inspects data, not only structure.
- [ ] **Step 4:** If the repo grades reverts, add the change to the revert harness list (`grep -rn "@CHANGES" t/database`).
- [ ] **Step 5: Regenerate the test schema dump** with `make test-schema`, so `Test::Registry::DB` loads the new table.
- [ ] **Step 6: Run** `carton exec prove -lv t/database/migrations-expand-only.t t/database/migration-verification.t`. Expected: PASS.

### Task 1.2: Contrast and SVG helpers (pure Perl)

**Files:** `lib/Registry/Brand/Contrast.pm`, `lib/Registry/Brand/Svg.pm`, `t/unit/brand-contrast.t`, `t/unit/brand-svg.t`

- [ ] **Step 1: Write the failing tests first.**
  - **Contrast:** `ratio('#ffffff', '#000000') == 21`. A pale accent such as `#f7e8f2` against white is < 4.5. Use the WCAG relative-luminance formula, the same maths as `contrastFailures` in `t/playwright/fixtures/ui-checks.js`. `composite($rgba, $under)` flattens a translucent colour onto its background.
  - **Accent check (the ruling above):** `accent_ok($hex)` returns the accent plus a derived dark variant, or dies naming the failed surface and its ratio. It must hold three conditions:
    1. ≥ 4.5 against the light card: `rgba(255,255,255,0.85)` composited over the light page background, both from `public/css/theme.css`;
    2. white text on the accent ≥ 4.5;
    3. a derived dark variant, the accent lightened in HSL steps until it passes, ≥ 4.5 against the dark card: `rgba(26,8,41,0.85)` over the dark page background.

    Tests:
    - the default `#bf349a` passes all three, and its dark variant is returned;
    - `#f7e8f2` fails condition 1;
    - a mid-tone such as `#e0a0c0` fails condition 2;
    - an accent whose lightening reaches white without passing fails condition 3, if one exists. If none can, the test asserts the lightening terminates.

    Before writing these, run each candidate through the formula and record its ratios in the test, so no test is written for a colour that cannot pass or cannot fail.
  - **SVG:** `clean($svg)` returns the cleaned markup, or dies with a message naming what it refused. It must refuse, not silently strip:
    - `<script>` and `<foreignObject>` elements;
    - any `on*` attribute;
    - `href` or `xlink:href` not starting with `#`;
    - `<use>` pointing outside the document;
    - `<!DOCTYPE` and `<!ENTITY` (XXE).

    A plain logo (`<svg viewBox="0 0 10 10"><rect .../></svg>`) passes unchanged.
- [ ] **Step 2: Implement.** Contrast is about 20 lines. For SVG, parse with an XML parser already in `cpanfile.snapshot`; check with `grep -i 'XML' cpanfile.snapshot`. If none is present, add `XML::LibXML` to the `cpanfile` and regenerate the snapshot in the same commit. Parse with network and entity loading off (`no_network => 1, expand_entities => 0, load_ext_dtd => 0`), then walk an allowlist of SVG elements and attributes. Do not use a regex.
- [ ] **Step 3: Run both tests.** Expected: PASS.

### Task 1.3: `Registry::DAO::TenantBrand` and `Tenant->brand`

**Files:** `lib/Registry/DAO/TenantBrand.pm`, `lib/Registry/DAO/Tenant.pm`, `t/dao/tenant-brand.t`

- [ ] **Step 1: Failing test** `t/dao/tenant-brand.t`:
  - `Tenant->brand` with no row returns `{ display_name => $tenant->name, logo_url => undef, accent => undef }`.
  - `set_brand($db, { accent_color => '#f7e8f2' }, $user_id)` dies, and the message names the surface and the contrast ratio.
  - `set_brand` with `#bf349a` stores it, and `brand` returns it together with its derived dark variant.
  - `set_brand` succeeds for a tenant-local admin, whose id is not in `registry.users` (ADR 007).
  - `set_brand` with an SVG logo stores the cleaned bytes and a `logo_sha256` of the stored bytes. `brand->{logo_url}` is `/brand/logo/<sha>`.
  - `set_brand($db, { logo => undef })` clears all three logo columns.
  - Each field falls back on its own: display name set, accent unset.
- [ ] **Step 2: Implement** `TenantBrand` as a `Registry::DAO::Object` with `table 'registry.tenant_brands'`. `set` upserts with `INSERT ... ON CONFLICT (tenant_id) DO UPDATE`, inside the DAO.
  - The accent goes through `Registry::Brand::Contrast::accent_ok`; the dark variant it returns is stored in an `accent_dark` value computed on read, not in a column.
  - `TenantBrand` has no `id` or `created_at`, so it does not use `Object::find`'s default order or `update`. Give it its own `for_tenant` and `set` methods.
  - PNG and WebP are checked by magic bytes and size. SVG goes through `Registry::Brand::Svg`.
- [ ] **Step 3:** `Tenant->brand($db)` and `Tenant->set_brand($db, $fields, $user_id)` delegate to `TenantBrand`. `brand` never selects the `logo` column; `logo_bytes($db, $sha)` does, for the logo route only.
- [ ] **Step 4: Run** `carton exec prove -lv t/dao/tenant-brand.t t/unit/no-sql-outside-dao.t`. Expected: PASS.

### Task 1.4: The `brand` helper and the logo route

**Files:** `lib/Registry.pm`, `lib/Registry/Controller/Brand.pm`, `t/controller/brand-logo.t`

- [ ] **Step 1: Failing test**, on a tenant host (`local $ENV{REGISTRY_BASE_DOMAINS} = 'localhost'`, `Host: <slug>.localhost`, as `t/controller/admin-connections.t:14,22` does):
  - `GET /brand/logo/<sha>` returns 200 with the stored type, `Cache-Control: public, max-age=31536000, immutable`, and `Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; sandbox`.
  - Any sha that is not this tenant's current logo gets 404: a stale one, another tenant's, or one that never existed. The route looks up only this tenant's row.
  - A tenant with no logo gets 404.
- [ ] **Step 2: Let a route set its own CSP.** The `after_dispatch` hook overwrites `Content-Security-Policy` on every response (`lib/Registry.pm:1076-1082`, ADR 001's shared policy). Change it to set the shared policy only when the response has none. Add a test that the logo route keeps its own policy and that an ordinary page still gets the shared one. Add a one-line amendment to ADR 001 recording that a route may set a stricter CSP.
- [ ] **Step 3: Helper.** `$c->brand` resolves `Tenant` for `$c->tenant` once per request and caches it in the stash. On the platform host it resolves to the platform tenant through `Tenant->platform`; there is no special case. The route is public (anonymous storefront visitors need the logo).
- [ ] **Step 4: Run the test.** Expected: PASS.

### Task 1.5: `/admin/brand`

**Files:** `lib/Registry.pm` (`$admin_only` group), `lib/Registry/Controller/Brand.pm`, `templates/admin/brand/index.html.ep`, `t/controller/admin-brand.t`

- [ ] **Step 1: Failing test.**
  - Admin GET returns 200. Staff get 403 (the `$admin_only` group).
  - A POST with a display name, an accent and a multipart logo upload saves all three.
  - A low-contrast accent re-renders the form with status 400 and the DAO's message.
  - A 300KB file is refused with a message.
- [ ] **Step 2: Implement.** The form uses design-system form classes and the dashboard layout (the shell replaces it in PR 3). Preview the accent on a sample button. Use `<input type="color">` plus a text field for the hex value.
- [ ] **Step 3: Run the test.** Expected: PASS.

### Task 1.6: Layouts and pages read the brand

**Files:** `templates/layouts/{dashboard,default,workflow}.html.ep`, `templates/index.html.ep`, `templates/registry-storefront/landing.html.ep`, `templates/tenant-signup/*.html.ep`, `templates/tenant-storefront/program-listing.html.ep`, and the tests below.

- [ ] **Step 1: Failing test** `t/controller/brand-on-every-layout.t`. As each persona, on a tenant host with brand `display_name => 'Audit Arts'`, request one page per layout: `/admin/dashboard`, `/auth/login`, a workflow first step, `/messages`. Assert:
  - the display name is in `<title>` and in the brand element;
  - `Tiny Art Empire` appears nowhere in the body;
  - "Powered by Registry" appears in the footer on the tenant host, and not on the platform host;
  - with an accent set, a `<style>` element sets `--color-primary`.
- [ ] **Step 2: Implement.** Replace every literal `TINY ART EMPIRE` / `Tiny Art Empire` with `brand->{display_name}`. When `logo_url` is set, render `<img src alt>` with the display name as `alt`. Emit the accent override in the head as one `<style>` setting `--color-primary` to the accent for `:root`, and to the derived dark variant for the dark-scheme selectors `theme.css` uses. Every value emitted is one `accent_ok` checked. `--color-primary-hover`, `-dark` and `-light` follow from the same two checked values; do not use unchecked `color-mix()`.
- [ ] **Step 3: Platform marketing copy.** `index.html.ep` and `registry-storefront/landing.html.ep` keep their sentences, with the platform's display name in place of the literal. Set the platform tenant's brand row (display name "Tiny Art Empire") in a data step of the migration, or through `registry platform` bootstrap config: check `Tenant->bootstrap_platform` and use whichever path already seeds platform data. The page reads the same afterwards; the name is now data.
- [ ] **Step 4: Fix the tests that assert the literal.** Run `grep -rn -i "tiny art empire" t` and read each hit; do not work from a list in this plan.
  - An **assertion** on the literal changes to the fixture tenant's display name, or to the platform's on the platform host.
  - A hit that is **fixture data** (a tenant or project name, as in `t/controller/registry-landing-page.t:54` and `t/database/retire-registry-storefront-session.t:35`) stays.
  - No test is deleted.
- [ ] **Step 5: "studio" copy.** First write `t/unit/no-studio-copy.t`. It fails on any word "studio" not part of "in-studio" in:
  - `templates/**/*.ep`, outside `%#` comments;
  - the `name`, `label`, `description` and `title` values in `workflows/*.y*ml`, for example `workflows/tenant-signup.yml:17,23` ("Your studio").

  Then run `grep -rn -i "studio" lib | grep -v -i "in-studio"` and fix user-facing strings there too. Change every use that means the customer organisation to "tenant" or the display name. That includes `#create-studio` and "your studio is live" in `templates/tenant-signup/*`. Update every test that matches those strings: `grep -rln -i "studio is live\|your studio\|create-studio" t` (Perl tests such as `t/controller/tenant-signup-completion.t:27` included, not only the Playwright specs). Keep element ids stable where a spec selects on them; rename the id and the selector together if you do change it.
- [ ] **Step 6: Run** the wide run, then `npx playwright test tenant-signup morgan lifecycle tenant-team --project=chromium --trace off`. Expected: all pass.
- [ ] **Step 7: Commit and push.** PR 1 is done when perigrin merges it.

---

## PR 2: Guard predicates and `Registry::Navigation`

Branch from `main` after PR 1 merges.

### Task 2.1: Split each guard into a predicate and its 403

**Files:** `lib/Registry.pm` (helpers at `require_role`, `require_platform_admin`, `require_operator`, around lines 776-865), `t/controller/guard-predicates.t`

- [ ] **Step 1: Failing test.** For each of admin, staff, parent and student on a tenant host, and the platform admin on the platform host:
  - `$c->has_role(@roles)`, `$c->is_platform_admin` and `$c->is_operator` return true or false and render nothing;
  - the existing `require_*` helpers still render 403, with the same JSON and HTML shapes as today.
- [ ] **Step 2: Implement.** Move each guard's decision into the new predicate, and have `require_*` call the predicate, then render the refusal. Keep one rule per guard.
- [ ] **Step 3: Name each route group's guard once.** A route item in the nav and its route must share one declaration, so the nav cannot drift from the route:
  - Every `under` that guards a nav target gets its guard as a named route default: `$r->under('/admin')->to(cb => $GUARD{admin_or_staff}, nav_guard => 'admin_or_staff')`. `%GUARD` is one hash of closures built from the predicates.
  - The `under` callbacks and `Registry::Navigation` both read that hash.
  - Messages (`/messages`) and the waitlist status page (`/waitlist/status`) have no `under` today, and decide inside their controllers (`lib/Registry/Controller/Messages.pm:16-27`). Put each behind an `under` with a named guard that admits exactly the roles its controller admits today. The controller's own checks stay; this adds the route-level declaration.
  - A test can then read `$route->pattern->defaults->{nav_guard}` by walking the router, with no mock.
- [ ] **Step 4: Run the test**, plus `t/security/` and the Messages and waitlist controller tests. Expected: PASS.

### Task 2.2: `requires_holding` on workflows

**Files:** `sql/deploy/workflow-requires-holding.sql` (+ revert, verify), `lib/Registry/DAO/Workflow.pm`, `workflows/platform-fee-refund-exception.yml`, `t/dao/workflow-requires-holding.t`

`workflow import` never updates a workflow that already exists (`from_yaml` returns the found row, `lib/Registry/DAO/Workflow.pm:266-270`). Tenant copies come from `registry.copy_workflow`, whose INSERT names its columns (`sql/deploy/workflow-provenance.sql:92-93`). So adding the field to the YAML alone reaches no deployed row. The migration has to do the work, as `workflow-roles-data.sql` did.

- [ ] **Step 1: Migration** `workflow-requires-holding`, looping over `registry` plus every tenant slug whose `workflows` table exists, as `sql/deploy/workflow-roles-data.sql` does:
  1. `ALTER TABLE %I.workflows ADD COLUMN IF NOT EXISTS requires_holding text` (nullable, no default);
  2. backfill by slug: `UPDATE %I.workflows SET requires_holding = 'operator' WHERE slug = 'platform-fee-refund-exception'`;
  3. replace `registry.copy_workflow` (`CREATE OR REPLACE`, the same body) with `requires_holding` added to both column lists of its INSERT, so every future copy carries it.

  **Verify** fails unless every `platform-fee-refund-exception` row, in `registry` and in every tenant schema that has one, has `requires_holding = 'operator'`. It also fails unless `copy_workflow`'s definition (`pg_get_functiondef`) names `requires_holding`. **Revert** restores the previous `copy_workflow` body and drops the column. Add the change to `@CHANGES` in `t/database/revert-round-trip.t`, in plan order. Regenerate the test dump.
- [ ] **Step 2: Failing test** `t/dao/workflow-requires-holding.t`:
  - after the migration, a tenant provisioned afterwards (`Tenant->provision`, which copies through `copy_workflow`) has `requires_holding = 'operator'` on its copy;
  - `from_yaml` on a new slug accepts `requires_holding: operator` and stores it, and refuses a value that names no resource in `registry.resources` (looked up through a DAO method);
  - `find` returns the field.
- [ ] **Step 3: Implement.** Add `field $requires_holding :param :reader = undef;` to `Workflow`, and parse it in `from_yaml` next to `roles` and `public` (`lib/Registry/DAO/Workflow.pm:248-263`). Add it to `to_yaml` beside `roles` (`Workflow.pm:216-217`), so an export keeps it.
- [ ] **Step 4:** Add `requires_holding: operator` to `workflows/platform-fee-refund-exception.yml`, so a fresh import of a new schema has it.
- [ ] **Step 5: Run the test**, `t/security/workflow-roles-cover-every-workflow.t`, `t/database/revert-round-trip.t` and `t/database/migration-verification.t`. Expected: PASS.

### Task 2.3: The run gate honours `requires_holding`

**Files:** `lib/Registry.pm` (`require_workflow_role`), `t/security/operator-workflows-need-the-holding.t`

- [ ] **Step 1: Failing test.** On a tenant host, a tenant admin GETs `/platform-fee-refund-exception` and gets 403; today it gets 200, per the audit. The tenant's copy carries `requires_holding` from Task 2.2's migration, not from a hand-seeded row. The platform admin on the platform host gets 200.
- [ ] **Step 2: Implement.** After the role check in `require_workflow_role`, if `$workflow->requires_holding` is set, refuse unless `Tenant->holds($db, <this tenant's id>, $holding)`. Use the same 403 rendering as the rest of the gate.
- [ ] **Step 3: Update the test that expected the old behaviour.** `t/controller/platform-fee-refund-exception.t`'s `find_refusal` helper expects `GET /platform-fee-refund-exception` to answer 200 with `X-As-Tenant` (line 159). It then expects the refusal at the step, in the subtests "other tenant admin refused" (172-177) and "platform admin acting as tenant refused" (185-191). Both are now refused at the gate. Change those two subtests to expect 403 on the GET; keep their intent, that neither can reach the refund.
- [ ] **Step 4: Run the test** and the wide run. Expected: PASS.

### Task 2.4: `Registry::Navigation`

**Files:** `lib/Registry/Navigation.pm`, `t/unit/navigation-items.t`, `t/controller/navigation-for-persona.t`

An item can never 403 because of how its visibility is built:
- A **workflow item** is visible only when the run gate would admit this request.
- A **route item** is visible only when its route's own named guard (Task 2.1 Step 3) admits it.

Two optional narrowings can hide an item further, never widen it:
- `audience` lists roles: for example, Family items are for parents even though `/parent` also admits staff.
- `tenant_does` names a workflow: the item shows only if this tenant can run that workflow. It ties a route item to what the tenant offers, so the platform tenant, which takes no bookings, sees no Messages, Payments or Attendance.

- [ ] **Step 1: Define the item list.** It is data, not code; groups are in display order.

```perl
# ABOUTME: Every nav item the app can show, and the rule for whether this request may see it.
# ABOUTME: Visibility asks the run gate or the route's own named guard, so a shown link cannot refuse.
use 5.42.0;
use Object::Pad;

class Registry::Navigation {
    # [ group, label, target => value, options ]
    # target: workflow => slug (href is /slug unless href => route name is given)
    #         route    => route name; its guard is the route's nav_guard default
    #         path     => literal path; its guard is the nav_guard of the route it resolves to
    our @ITEMS = (
        [ Platform => 'Tenants',   route => 'platform_tenants' ],
        [ Platform => 'Revenue',   route => 'platform_revenue' ],
        [ Platform => 'Usage',     route => 'platform_usage' ],
        [ Platform => 'Runbook',   route => 'platform_runbook' ],
        [ Platform => 'Settings',  route => 'platform_settings' ],
        [ Platform => 'Jobs',      path  => '/platform/jobs' ],
        [ Platform => 'Return a platform fee', workflow => 'platform-fee-refund-exception' ],
        [ Today    => 'Dashboard', workflow => 'admin-dashboard', href => 'admin_dashboard' ],
        [ Today    => 'Day view',  workflow => 'in-studio-day-view' ],
        [ Today    => 'Attendance', route => 'teacher_dashboard', tenant_does => 'attendance-check' ],
        [ Today    => 'Make-up bookings', workflow => 'makeup-booking' ],
        [ Today    => 'Requests',  workflow => 'entitlement-decision' ],
        [ Programs => 'Sessions',  workflow => 'session-setup' ],
        [ Programs => 'Classes',   workflow => 'in-studio-class-setup' ],
        [ Programs => 'Schedule',  workflow => 'in-studio-schedule' ],
        [ Programs => 'Offers',    workflow => 'offer-publishing' ],
        [ Programs => 'Locations', workflow => 'location-management' ],
        [ People   => 'People',    route => 'admin_people' ],
        [ People   => 'Add a user', workflow => 'user-creation' ],
        [ People   => 'Messages',  route => 'messages_index', audience => [qw(admin staff)], tenant_does => 'session-checkout' ],
        [ Money    => 'Payments',  route => 'admin_billing', tenant_does => 'session-checkout' ],
        [ Settings => 'Brand',     route => 'admin_brand' ],     # the route Task 1.5 adds; name it admin_brand there
        [ Settings => 'Domains',   route => 'admin_domains' ],
        [ Settings => 'Templates', workflow => 'template-editor', href => 'admin_templates' ],
        [ Settings => 'Connected apps', route => 'admin_connections' ],
        [ Family   => 'Home',      route => 'parent_dashboard', audience => ['parent'] ],
        [ Family   => 'Book',      path  => '/',                audience => ['parent'] ],
        [ Family   => 'Messages',  route => 'messages_index',   audience => ['parent'] ],
        [ Family   => 'Waitlist',  route => 'waitlist_status',  audience => ['parent'] ],
    );
    ...
}
```

  - **No student items in PR 2.** Students reach `/parent` and `/messages` only in PR 4, which adds `student` to those audiences and routes together.
  - **Older program-* flows.** `program-creation`, `program-type-management`, `program-location-assignment` and `program-setup` are deliberately absent (ADR 008 decision 5).
  - **Teaching staff.** For staff who teach, `Today` sorts first. Ask `Registry::DAO::Event` (add `teaches_soon($db, $user_id, 14)` if no such method exists) whether the user is `teacher_id` of an event in the next 14 days. Ordering only; it grants nothing.

- [ ] **Step 2: Visibility rule**, in `for($c)`:
  - **Workflow item:** visible when the same checks `require_workflow_role` makes for a fresh start would pass, asked without rendering:
    - the slug's row exists in this tenant's schema and is not disabled;
    - its `roles` contain `$c->tenant_role`, or it is `public`;
    - `( Workflow->can_run($db, $workflow, $runner) )[0]` is true. `can_run` returns a list, and its refusal string is true in scalar context (`lib/Registry/DAO/Workflow.pm:91-101`; see the indexing at `lib/Registry.pm:1647`). Use the runner the gate uses.
    - if `requires_holding` is set, `Tenant->holds` for this tenant.

    Extract the shared part of `require_workflow_role` into a non-rendering predicate, `$c->may_start_workflow($slug)`, and have the gate call it. One rule, two callers, as in Task 2.1.
  - **Route item:** visible when the route's `nav_guard` predicate is true (for a `path` item, the guard of the route the path resolves to). A route with no `nav_guard` is public.
  - **Narrowing:** then `audience`, if given, must contain the person's tenant role, and `tenant_does`, if given, must pass `may_start_workflow` for that slug, ignoring the person's role. It asks what the tenant offers, so it uses the tenant's right only.
  - A lookup that dies hides that item and logs at warn; the page still renders. Cache the result in the stash for the request. Empty groups are dropped.
- [ ] **Step 3: Unit test** `t/unit/navigation-items.t`:
  - every `route` and `href` names a route that exists (`$app->routes->find`);
  - every `path` resolves to a route;
  - every `workflow` and `tenant_does` has a YAML file in `workflows/`;
  - every `under` in the app that guards a GET route a nav item points to carries a `nav_guard` default naming a key of `%GUARD`. Read the defaults by walking the router (`$route->pattern->defaults`); nothing is typed twice.
  - **Bracket the property.** Copy the app's route table into a scratch app in the test, attach the wrong `nav_guard` to one route, and check the test catches it; then check it passes on the real router. A test that cannot fail proves nothing.
- [ ] **Step 4: Persona test** `t/controller/navigation-for-persona.t`. Build a tenant that accepted Solo, the same as `t/playwright/setup_payment_test_data.pl` (`accept_solo`); an admin, a staff member and a parent in it, each through `Tenant->add_user` with the role; and the platform admin. Expected labels (this table is the oracle, and the spec's table points here):

  | Persona | Expected groups and items |
  |---|---|
  | Tenant admin | Today: Dashboard, Day view, Attendance, Make-up bookings, Requests · Programs: Sessions, Classes, Schedule, Offers, Locations · People: People, Add a user, Messages · Money: Payments · Settings: Brand, Domains, Templates, Connected apps |
  | Tenant staff | Today: Dashboard, Day view, Attendance, Make-up bookings · Programs: Locations · People: People, Add a user, Messages · Settings: Connected apps |
  | Parent | Family: Home, Book, Messages, Waitlist |
  | Platform admin (platform host) | Platform: all seven · People: People, Add a user · Settings: Brand, Domains, Templates, Connected apps, and no Today, Programs, Messages or Payments |

  - Derive the staff row from the YAML `roles` at the time of work: a workflow whose `roles` excludes staff drops out of the staff row. Correct the table if the YAML says otherwise, and say so in the commit.
  - The platform row depends on Task 2.5. If the platform tenant cannot run `user-creation` or `template-editor`, those items drop from its row; record that in the commit.
  - For each persona, assert the exact labels. Then **request every returned href as that persona and assert the status is not 403 and not 5xx.** That is the property the audit crawl measured, now enforced.
  - Then end the tenant's Solo right (expire its entitlement through the DAO), and assert that the workflow items and the `tenant_does` items disappear for the tenant admin.
- [ ] **Step 5: Run the tests**, `t/unit/no-sql-outside-dao.t`, and the wide run. Expected: PASS.

### Task 2.5: The platform tenant offers no studio workflows

ADR 008's principle: the platform tenant runs the platform and needs no program setup or attendance. Navigation reads that from the platform tenant's own run rights, so the rights must say it.

- [ ] **Step 1: Failing test** `t/dao/platform-runs-no-studio-workflows.t`. On a database deployed to `main` plus this PR, `( Workflow->can_run(...) )[0]` for the platform tenant is false for each of these:
  - `session-setup`, `in-studio-class-setup`, `in-studio-schedule`, `in-studio-day-view`, `makeup-booking`, `offer-publishing`, `location-management`;
  - `admin-dashboard`, `attendance-check`, `entitlement-decision`, `session-checkout`.

  It is true for `platform-fee-refund-exception`. If the test passes on day one, the data already says it: record that and skip Step 2.
- [ ] **Step 2: If it fails,** stop and ask perigrin before writing a migration. Report which rights the platform tenant holds and from which offer version (`registry.entitlements` with `holder_tenant_id` = the platform's id). Ending them is a change to ADR 004's reach for the platform; it follows the `retire-stale-workflows` pattern only with his ruling.

### Task 2.6: File the program-* removal issue

- [ ] Create a GitHub issue on `tamarou/registry`: "Retire program-creation, program-type-management, program-location-assignment and program-setup". Link the spec's decision table. List the templates, steps, YAML and tests involved (`grep -rln "program-creation\|program-type-management\|program-location-assignment\|program-setup" lib templates workflows t`). It follows the `retire-stale-workflows` pattern (a new Solo version without their run rights). Do not implement it here.
- [ ] **Commit and push.** PR 2 is done when perigrin merges it.

---

## PR 3: One shell, mobile first

Branch from `main` after PR 2 merges. This PR is the largest. Commit it task by task, so review can follow each move.

### Task 3.0: Edited tenant copies, before anything is removed

`template import registry` refreshes only **unedited** tenant copies (`Template->refresh_tenant_copies`, `lib/Registry/DAO/Template.pm:157-177`). An edited copy of any page template still names the old layout and uses the old helper classes, and shadows the file (`lib/Mojolicious/Plugin/DBTemplates.pm:38-67`).

- [ ] **Step 1: A pre-check migration**, `shell-precheck`, looping over `registry` and every tenant schema with a `templates` table. It `RAISE`s, which stops the deploy, listing every edited row that would break: one that differs from the registry original and either names `layout 'dashboard'`, `layout 'default'` or `layout 'teacher'`, or uses a class from `app.css` section 13 (UTILITY CLASSES). With no such rows it changes nothing; it is an expand.
- [ ] **Step 2: Run it** against a copy of production's template rows. Get one through perigrin; do not connect to production yourself. If it raises, stop and report the rows to perigrin. Their fate is his ruling, not this plan's.
- [ ] **Step 3:** Only after Step 2 is clean do Tasks 3.5 Step 4 and 3.8 remove anything.

### Task 3.1: The shell's CSS, mobile first

**Files:** `public/css/app.css` (new section "18. PAGE SHELL"), `docs/design-system.md` (new "Page shell" section)

- [ ] **Step 1: Write the section base-first.** Phone styles come first. Layers are only `@media (min-width: 768px)` and `@media (min-width: 1280px)`.
  - **Classes:** `.shell`, `.shell-bar`, `.shell-brand`, `.shell-menu-button`, `.shell-sheet`, `.shell-group`, `.shell-group-title`, `.shell-link`, `.shell-link[aria-current="page"]`, `.shell-main`, `.shell-footer`, `.shell-back`.
  - **Tokens only.** Use `var(--space-*)`, `var(--font-size-*)`, `var(--color-primary)` and `var(--card-bg)`. No hex values, no `!important`.
  - **Bar height:** at most 56px under 768px.
  - **The bar is not sticky beyond itself.** `position: sticky; top: 0`, and only the bar sticks; the sheet is a `<dialog>`.
  - **Touch targets:** at least 44px.
- [ ] **Step 2:** Add `overflow-wrap: anywhere` to the connection URL element in `templates/admin/connections/index.html.ep` (the audit's 173px overflow). Use a class in the new section, not inline style.
- [ ] **Step 3:** In the workflow form styles, lay out a fieldset's radio and checkbox labels inline beside their input (the audit's session-setup Program step). Find the rule with `grep -n "fieldset\|input\[type=\"radio\"\]" public/css/app.css`.
- [ ] **Step 4:** Document the shell in `docs/design-system.md`: anatomy, breakpoints, how the brand accent overrides tokens, and the one rule that nav items come from `Registry::Navigation`, never from a template.

### Task 3.2: `layouts/app.html.ep`, the nav partial and the sheet script

**Files:** `templates/layouts/app.html.ep`, `templates/layouts/_nav.html.ep`, `public/js/components/nav-sheet.js`

- [ ] **Step 1: Write the layout.** It merges the head of the four layouts: theme script, CSS, CSRF meta, the CSRF form injector, HTMX config with `X-CSRF-Token`, `content 'head'` and `content 'javascript'`. Diff the four layouts so nothing one of them sets is lost (for example `data-layout`, and `default`'s `enable_background_effects`).
- [ ] **Step 2: Bar contents.** The brand (logo or display name) links to the person's home: the first item of their nav, or `/` when signed out. Signed in, it shows the Menu button and the person's initial. Signed out, it shows "Sign in". At 768px and up the groups render as buttons with dropdown panels; this can be the same markup with CSS layers.
- [ ] **Step 3:** `_nav.html.ep` renders `Registry::Navigation->for($c)`. It is the only place nav markup is written. It sets `aria-current="page"` from the current route name or path; read `current_route()` as `platform/_nav.html.ep` does.
- [ ] **Step 4:** `nav-sheet.js` opens the `<dialog>` with `showModal()`, sets `aria-expanded` on the button, closes on Escape, backdrop click and link click, and returns focus to the button. With no JS the button is a link to `#site-nav` and the nav renders inline. Also add `htmx:afterSwap` handling if the sheet's nav is ever swapped; today it is not.

### Task 3.3: The 403 page

**Files:** `templates/errors/forbidden.html.ep`, `lib/Registry.pm` (the `require_*` render branches), `t/controller/forbidden-page.t`

- [ ] **Step 1: Failing test.** Staff on a tenant host GETs `/admin/billing` and gets 403. The body is the shell, with a heading saying the page needs an admin and a link to the staff home. JSON and `X-Requested-With` requests still get `{"error":"Forbidden"}`.
- [ ] **Step 2: Implement.** In each `require_*` refusal branch, render `errors/forbidden` with the shell, status 403. A refusal for an anonymous user keeps today's redirect to sign-in.

### Task 3.4: The workflow layout extends the shell, with a back link

**Files:** `templates/layouts/workflow.html.ep`, `lib/Registry/Controller/Workflows.pm`, `lib/Registry/DAO/WorkflowRun.pm` (only if run data needs a key), `t/controller/workflow-back-link.t`

- [ ] **Step 1: Failing test.** Start `/session-setup` as an admin, with `Referer: /admin/dashboard` on the tenant host. Every step page has `.shell-back` linking to `/admin/dashboard`. A run started without a referrer links to the admin's home. A referrer from another host is ignored.
- [ ] **Step 2: Implement.** When a run starts, store the same-host referrer path in the run's data under a reserved key (check `WorkflowRun` for an existing metadata spot before adding one). The workflow layout reads it into the back link. The layout becomes `% extends 'layouts/app'`, and keeps the header, progress and navigation blocks.
- [ ] **Step 3: Keep what `t/controller/workflow-layout.t` asserts.** It checks four things (lines 41-55, 71-78):
  - `body[data-layout="workflow"]`;
  - `main[data-component="workflow-container"]`;
  - the `workflow-progress.js` script tag;
  - the title "Welcome to Tiny Art Empire".

  The shell keeps the first three. A workflow page sets `data-layout="workflow"` on the shell's body, and the workflow layout keeps its container and script. The title assertion changes to the platform's display name, from Task 1.6. Add assertions for the shell bar and the back link.

### Task 3.5: Move every template onto the shell

**Files:** every template with `layout 'dashboard'`, `layout 'default'`, `layout 'workflow'` or `extends 'layouts/workflow'` (135 files today: `grep -rlE "(layout|extends) '?(layouts/)?(dashboard|default|workflow)" templates`); `templates/platform/*.html.ep`; `t/unit/no-utility-classes.t`

- [ ] **Step 1: Write `t/unit/no-utility-classes.t` first.**
  - It holds `@MOVED`: templates on the shell.
  - It fails if any of them contains a class token defined in `app.css` section 13, "UTILITY CLASSES". Parse that section's selectors, from its heading to section 14's, out of `public/css/app.css`; do not type a list. `.hidden` is in section 14, "STATE CLASSES", and scripts toggle it with `classList` (`templates/admin-dashboard/dashboard-overview.html.ep`, `templates/messages/compose.html.ep`, and `public/js`). It is a state class, not a helper; it stays, and the test does not flag it.
  - It also fails if a template in `@MOVED` names a layout other than `app` or `workflow`.
- [ ] **Step 2: Move the templates in batches, one commit per batch:**
  1. `admin/*`
  2. `admin-dashboard/*`
  3. `teacher/*`
  4. `parent_dashboard/*`
  5. `messages/*`
  6. `waitlist/*`
  7. `auth/*`
  8. `oauth/*`
  9. `platform/*`: drop `platform/_nav` and the include; update `t/security/platform-nav.t` to assert that the shell shows the Platform group on every platform route
  10. `locations/*`, `terms`, `not_found`, `exception*`, `workflow-not-included`
  11. `tenant-storefront/*`, `registry-storefront/*`, `index`
  12. the workflow step templates: no change beyond helper classes, because their layout already extends the shell

  For each batch: switch the layout, swap each helper class for a design-system class or a semantic class added to `app.css`, add the files to `@MOVED`, then run the controller tests for those pages and `t/unit/no-utility-classes.t`.
- [ ] **Step 3: Storefronts and the landing page** keep `no_container` and background effects through the shell's options; they are full-bleed pages. They show the bar with brand and "Sign in", or the Menu button when signed in.
- [ ] **Step 4: Update the tests pinned to what this PR removes, before removing it.** Each keeps its intent against the shell:
  - `t/css/structure.t:41-48` opens `layouts/teacher.html.ep`, and `:104` asserts `.hidden`;
  - `t/frontend/js-fixes.t:12-14,29-35` reads all four layouts;
  - `t/css/layout-fixes.t:23-32` asserts `nav.workflow-nav` and `position: fixed`;
  - `t/css/style.t:88,113-118` asserts `.teacher-` and helper-class patterns;
  - `t/css/classless.t:60` asserts `.hidden`;
  - `t/priceops/day-one.t:301,305` asserts `content_is('Forbidden')`, which Task 3.3 turns into a page;
  - `t/controller/staff-account-creation.t:61`, `t/user-journeys/jordan/01-admin-dashboard.t:89-92`, `t/user-journeys/amara/01-attendance.t:80-87`, `t/controller/platform-usage.t:179`, `t/security/platform-cli-has-admin-screen.t:49,207`;
  - PR 2's `t/controller/guard-predicates.t`, whose "same HTML shapes as today" becomes "the forbidden page".

  Then find any others: `grep -rln "dashboard-nav\|workflow-nav\|workflow-logo\|teacher-\|platform/_nav\|layouts/\(dashboard\|default\|teacher\)" t`. Line numbers are from `4a071db`; re-find them by content.
- [ ] **Step 5: Remove the old layouts:** `layouts/dashboard`, `layouts/default`, `layouts/teacher`. `grep -rn "layout 'dashboard'\|layout 'default'\|layout 'teacher'\|layouts/default" templates lib` must return nothing. Delete the `.dashboard-nav*`, `.workflow-nav` and `.teacher-*` rules from `app.css`.
- [ ] **Step 6: Delete section 13's helper-class definitions** from `app.css` once `t/unit/no-utility-classes.t` covers every template. Before deleting, `grep -rn "classList\|className" public/js templates` for any section-13 class a script toggles, and move it to section 14 if one is found. Make `@MOVED` "all templates" by globbing.

### Task 3.6: Background workflows answer 404 in a browser

**Files:** `lib/Registry.pm` or `lib/Registry/Controller/Workflows.pm`, `t/controller/background-workflow-404.t`

- [ ] **Step 1: Failing test.** As admin, `GET /attendance-check` returns 404 (it returns 500 today), and so does `GET /entitlement-stripe-move`.
- [ ] **Step 2: Implement.** Find how a workflow is marked as run by a job. Check `Registry::Job::AttendanceCheck` and the two YAMLs for a field such as `background` or `trigger`. If no field exists, add `background: true` to both YAMLs and to `from_yaml`. That needs no column, if the import already stores unknown keys in the workflow's metadata JSON; check, and if not, use a nullable column with the same pattern as Task 2.2. The `/:workflow` GET answers 404 for a background workflow.

### Task 3.7: Nav and shell tests replace the old ones

**Files:** `t/controller/dashboard-navigation.t` (rewrite), `t/playwright/shell.spec.js` (new)

- [ ] **Step 1:** Rewrite `t/controller/dashboard-navigation.t` to assert the shell's nav for each persona, against `Registry::Navigation`, with no literal link lists.
- [ ] **Step 2:** New `t/playwright/shell.spec.js`, on a tenant host signed up through the funnel (as `morgan.spec.js` does), for admin, staff and parent at 375×812, and for the platform admin on the platform host (PR 4 adds the student):
  - the bar is no taller than 64px;
  - the Menu button opens the sheet, Escape closes it, and focus returns to the button;
  - every nav link answers below 400;
  - the display name is visible;
  - horizontal overflow is 0 at 375, 768, 1280 and 1920 (use `horizontalOverflow` from `fixtures/ui-checks.js`);
  - `captureScreens` runs at each step.
- [ ] **Step 3: Update** every Playwright spec that selected `.dashboard-nav`, `.workflow-logo` or a literal nav link: `grep -rln "dashboard-nav\|workflow-logo\|dashboard-nav-link" t/playwright`. Select by role and name instead (`getByRole('link', { name: 'People' })`), after opening the menu at phone size.

### Task 3.8: Tenant copies of templates

- [ ] **Step 1:** Task 3.0 must have run clean.
- [ ] **Step 2:** Removed layouts must not survive as tenant rows that still render. Add a data migration that deletes the unedited `layouts/dashboard`, `layouts/default` and `layouts/teacher` rows from registry and every tenant schema, following `sql/deploy/retire-stale-workflows.sql`'s loop. Its verify checks that no such rows remain. The release still serving during deploy falls back to its own layout files when the row is gone (`DBTemplates.pm:44-63`); state that in the migration's comment.
- [ ] **Step 3: Run** the wide run and the full Playwright suite (`npx playwright test --project=chromium --trace off`). Expected: all pass. Commit and push. PR 3 is done when perigrin merges it.

---

## PR 4: Students and parents

Branch from `main` after PR 3 merges.

### Task 4.1: Remove the phantom `instructor` role

**Files:** `lib/Registry/Controller/Messages.pm` (lines 21, 79, 182, 204, 245), `lib/Registry.pm` (`started_by`, around line 884), `t/controller/messages-roles.t`

- [ ] **Step 1:** `grep -rn "instructor" lib templates t` lists every reference. Remove `instructor` from each regex; staff already covers teaching staff.
- [ ] **Step 2: Run** the Messages tests and `t/security/`. Expected: PASS.

### Task 4.2: Students get the family surface

**Files:** `lib/Registry.pm` (`/parent` under: add `student`), `lib/Registry/Controller/ParentDashboard.pm`, `lib/Registry/Controller/Messages.pm`, the parent dashboard DAO it calls, `t/controller/student-dashboard.t`

**A student's own bookings** are the ones the student account holds itself. This uses links that already exist; no new one is added:
- entitlements with `holder_user_id` = the student's user id;
- enrollments with `student_type = 'individual'` and `student_id` = the student's user id.

A booking a parent made for a child (`family_member_id` / `holder_family_member_id`) stays the parent's. No user account is linked to a family member (`registry.family_members` has only `family_id`), so a student account never sees it. This is the author's reading of ADR 008 decision 8 at assessment; perigrin may overrule it.

- [ ] **Step 1: Failing test** `t/controller/student-dashboard.t`, on a tenant host. Seed a parent with a child, the child's booking and a pay link; and a student who holds one entitlement of their own and one individual enrollment.
  - The student gets 200 from `/parent/dashboard`, showing exactly their two bookings.
  - **Negative cases:** the student sees neither the parent's child's booking nor the parent's pay link, and neither does a second student in the same tenant.
  - The student gets 200 on `/messages` and sees only messages whose recipient is their user id. Messages are fetched with `recipient_type = 'parent'` today (`lib/Registry/DAO/Message.pm:166-192`); add the student case there, in the DAO.
- [ ] **Step 2: Implement.**
  - Add `student` to the `/parent` guard and to the messages guard (Task 2.1 Step 3's named guards).
  - Add the student scoping above to the parent dashboard's DAO calls.
  - Messages lets `student` read their own messages; composing stays staff-only.
- [ ] **Step 3:** Add `student` to the `audience` of the four `Family` items. Add a student persona to `t/controller/navigation-for-persona.t`, expecting Family: Home, Book, Messages, Waitlist, with every href answering below 400. Add the student to `t/playwright/shell.spec.js`.
- [ ] **Step 4: Run** the wide run. Commit and push. PR 4 is done when perigrin merges it.

---

## PR 5: Coverage test and the missing journeys

Branch from `main` after PR 4 merges.

### Task 5.1: Every workflow and page route has a journey

**Files:** `t/security/every-route-has-a-journey.t`, `t/playwright/journey-exclusions.json`

A mention of a route in a spec's source is not a visit, so coverage is declared by **tags** and proven at run time.

- [ ] **Step 1: The run-time half**, in `t/playwright/fixtures/base.js`:
  - A test declares what it covers with Playwright tags: `test('...', { tag: ['@journey:session-setup', '@route:admin_people'] }, ...)`. `@journey:<slug>` names a workflow; `@route:<name>` names a GET route, with its pattern taken from the app's route table.
  - The fixture records every main-frame navigation the test makes.
  - After the test, the fixture **fails** it unless, for each tag, some recorded URL's path matches the workflow (`/<slug>` and its steps) or the route's pattern, with `:placeholders` matching one segment.
  - A tag therefore cannot pass without the visit.
- [ ] **Step 2: The static half**, `t/security/every-route-has-a-journey.t`:
  - Collect every `workflows/*.y*ml` slug, and every GET route the router declares. Exclude HTMX fragment routes (the `admin_dashboard_*` and `parent_dashboard_*` children), `/.well-known/*`, `/mcp`, `/brand/logo/:sha`, and redirect-only routes.
  - For each, require either a `@journey:` or `@route:` tag in some `t/playwright/*.spec.js`, or an entry in `journey-exclusions.json` with a non-empty `reason`.
  - Fail with the list of uncovered routes. An exclusion or tag naming something that no longer exists also fails.
  - **Bracket it:** check in a scratch copy that removing one tag turns the test red, and that it is green on the finished tree.
- [ ] **Step 3: Seed the exclusions**, each with its reason:
  - `attendance-check` and `entitlement-stripe-move`: "background workflow, run by a Minion job; 404 in a browser";
  - `registry-storefront`: "served at `/` on the platform host, covered by `@route` on the root";
  - `program-creation`, `program-type-management`, `program-location-assignment` and `program-setup`: "leaving the nav and to be retired, ADR 008 decision 5; no journeys are written".

  Every other uncovered route gets a journey in Task 5.2, or an exclusion perigrin approves.
- [ ] **Step 4: Tag the existing specs** with what they already drive. Run the static test; whatever is still uncovered is the gap list for Task 5.2, computed rather than typed.

### Task 5.2: Journeys for each gap, on tenant hosts

**Files:** one spec per gap, under `t/playwright/`. Seeding goes in `t/playwright/setup_*.pl` and the shared tenant-signup helper.

- [ ] **Step 1: One tenant-host fixture.** Extract the signup-through-the-funnel steps from `morgan.spec.js` into `journey_helpers.js` as `signUpTenant(page, testDB, state)`, returning `{ slug, adminId, staffId }`. Add `seedFamily(testDB, slug)`, which creates a parent with a child and a student, as the audit seed did (`copy_user` then `add_user` with the role). `morgan.spec.js` then calls the helper, so there is one copy.
- [ ] **Step 2: Write each journey.** Each drives the workflow from its nav link (open the Menu at phone size, click the item) to its completion page, on `http://<slug>.localhost:3001`. It carries its `@journey:` tag, asserts the result in the database through `queryJson`, calls `captureScreens` at every step, and asserts zero overflow. The expected gaps are below; Task 5.1 Step 4's computed list is the authority where the two differ.

  | Workflow | Persona | Entry |
  |---|---|---|
  | `session-setup` | admin | Programs → Sessions |
  | `in-studio-class-setup` | admin | Programs → Classes |
  | `in-studio-schedule` | admin | Programs → Schedule |
  | `offer-publishing` | admin | Programs → Offers |
  | `in-studio-day-view` | staff | Today → Day view |
  | `makeup-booking` | staff | Today → Make-up bookings |
  | `in-studio-booking` | parent, anonymous | storefront → Book |
  | `entitlement-decision` | admin | Today → Requests |
  | `platform-fee-refund-exception` | platform admin (platform host) | Platform → Return a platform fee |
  | `template-editor` | admin | Settings → Templates, through to a saved edit |
  | `workflow-creation` | admin | URL only, since it has no nav item. Either add an exclusion with a reason agreed with perigrin, or add it to the Settings group, which is a spec change. Ask before writing this journey. |

  Steps already covered elsewhere are reused through helpers, not repeated: for example `priceSession` for session-setup's pricing.
- [ ] **Step 3: Every journey checks its nav.** In `fixtures/base.js`, after each test that signed someone in, the fixture opens the Menu at 375px, requests every nav link with that persona's cookies, and fails the test on any status of 400 or above. Every journey now checks the nav of the persona it signs in as, as the spec's sequence asks.
- [ ] **Step 4: Platform-host journeys.** The audit found 108 of 154 journey screens ran on the platform host.
  - The fixture records the host of every signed-in navigation.
  - It fails a test that signs in on the platform host (`127.0.0.1:3001`) unless the test's spec is listed in `t/playwright/platform-journeys.json`, with a reason saying the journey is about the platform: signup, the platform screens, the platform's own billing.
  - Seed that list only with specs whose subject is the platform. Every other failing spec is moved to a tenant host with `signUpTenant` (Step 1), with its `setup_*.pl` seeding the tenant's schema instead of `Tenant->platform`.
  - Done when the full Playwright run is green with the fixture check on.
  - Bound: the specs to move are exactly those the fixture fails on its first run. List them in the PR description before moving any.
- [ ] **Step 5: Run** `npx playwright test --project=chromium --trace off` and the wide `prove` run. Expected: all pass, and `t/security/every-route-has-a-journey.t` passes with only the seeded exclusions plus any perigrin approved.
- [ ] **Step 6: Re-run the audit as a regression check.** Run with `UI_SCREENSHOTS=<dir>`, then `node t/playwright/screens-report.js <dir>`. Confirm zero overflow, and nav height ≤ 64px at phone width, on every captured screen. Publish the contact sheet to perigrin. Commit and push. PR 5 is done when perigrin merges it.

---

## Out of scope (tracked elsewhere)

- Retiring the older program-* workflows (the issue from Task 2.6).
- pvm bugs #785, #786 and #787 (environment, not app).
- Any tenant theme beyond name, logo and accent.
