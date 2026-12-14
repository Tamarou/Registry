# Tenant-Configured Navigation and Brand Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Every tenant shapes its own UI from homes it can edit. Every page is navigable on a 375px phone and shows the brand of the tenant whose host it is. No menu entry can refuse the person it is shown to.

**Decision:** `docs/decisions/008-tenant-driven-navigation-and-brand.md`. **Spec:** `docs/superpowers/specs/2026-12-14-tenant-driven-navigation-and-brand-design.md`. Audit: https://claude.ai/artifact/CK72WQkfbtRyFwCjru21Pe.

**Architecture:** Six PRs, each off `main`, each merged with a merge commit before the next starts. Each leaves `main` green and shippable.

1. Brand.
2. Guards and gates: guard predicates, `requires_holding`, `may_start_workflow`, the HTMX fragment hook.
3. Homes: the home step, thin page workflows, the default homes, the Solo version that grants them, and sign-in landing on homes.
4. The shell: one mobile-first layout whose menu is the viewer's home menu, the 403 page, and every template moved onto it.
5. Students on the family home.
6. The coverage test and the missing tenant-host journeys.

**Tech Stack:** Perl 5.42 (pvm), Object::Pad, Mojolicious, Mojo::Pg, PostgreSQL, Sqitch, HTMX, Playwright, `prove`.

## Global Constraints

Every task implicitly includes these.

- **100% pass rate, pristine output.** No skips, no TODO tests, no new warnings. A failing test you did not expect is a stop-and-report, not a skip.
- **No mocks of Registry's own code.** Third-party HTTP (Stripe) only.
- **No SQL outside `lib/Registry/DAO/`.** That covers controllers, plugins, `Registry.pm` and templates. `t/unit/no-sql-outside-dao.t` enforces it, and its allowlist may only shrink.
- **Migrations expand only.** New tables, nullable columns, functions, indexes and data changes. `t/database/migrations-expand-only.t` enforces it. Verify scripts check the data a change leaves, not just its structure (`deploy.verify` is on).
- **A YAML change reaches no deployed workflow by itself.**
  - `from_yaml` returns an existing workflow untouched (`lib/Registry/DAO/Workflow.pm:266-270`).
  - Tenant copies come from `registry.copy_workflow`, which names its columns (`sql/deploy/workflow-provenance.sql:92-93`).
  - A held tenant copy is never refreshed (`Tenant->_reconcile_tenant`).

  So every change to an existing workflow, step label or step metadata ships with a data migration, as `sql/deploy/rebuild-stale-location-management.sql` and `sql/deploy/tenant-signup-checks-place.sql` do.
- **Templates are also stored in the database.** `Mojolicious::Plugin::DBTemplates` serves the request tenant's copy when the registry index knows the name, and that copy shadows the file.
  - The test dump holds one template row.
  - The first request through `Test::Registry::Mojo` fires `before_server_start`, which imports every template and workflow into `registry` (`lib/Registry.pm:986-991`), so controller tests render the database copy from then on.
  - Deployment refreshes unedited tenant template copies (`Template->refresh_tenant_copies`, `lib/Registry/DAO/Template.pm:157-177`); edited copies are left alone.
- **Test-only code lives in `t/lib/`.**
- **Design system only.** Use `theme.css` tokens and design-system classes. Add no class in the style of `app.css` section 13 (UTILITY CLASSES).
- **User-facing copy says "tenant", never "studio", for the customer organisation.** "In-studio" in workflow names means a physical class, and stays.
- **Every new file starts with two `# ABOUTME: ` lines** (`%# ABOUTME:` in templates).
- **Perl style.** `use 5.42.0;` and `use Object::Pad;`. Methods take no explicit `$self`. Use `isa`, not `ref eq`. Comments are evergreen.
- **Environment.** `PATH` comes from `pvm init` (the session's `.bashrc`), then:
  `EMAIL_SENDER_TRANSPORT=Test LANG=C.UTF-8 STRIPE_SECRET_KEY=ci_placeholder_not_a_stripe_key`.
  Add `PATH=/usr/lib/postgresql/16/bin:$PATH` where `initdb` is not on `PATH`. Never use a live Stripe key. `t/service/stripe-async-bug.t` needs live Stripe and fails in a sandbox; that is the only allowed failure.
- **Single test:** `carton exec prove -lv t/path/file.t`. **Wide run:** `carton exec prove -lr -j4 t/`, which is what CI runs. Every PR ends with the wide run.
- **Playwright:** `npx playwright test <spec> --project=chromium --trace off`. Set `PW_CHROMIUM_PATH=/opt/pw-browsers/chromium` in the cloud sandbox.
- **Line numbers** are from `4a071db`. Re-find each by content before editing.
- **Commits.** End every commit message with the session's attribution lines. Push the branch; open a PR only when perigrin asks.

## Owner rulings this plan depends on

All are recorded in ADR 008:

- the tenant-configured UI from existing primitives;
- the host choosing the brand;
- the amended accent rule;
- the shell;
- teacher as staff;
- students on the family home.

**Two points are the author's reading, which perigrin may overrule:**
- a student's own bookings are the entitlements they hold (Task 5.2);
- the new default workflows reach tenants through a new Solo version (Task 3.4). That step stops for his go-ahead before publishing.

---

## PR 1: Brand

Branch `claude/tenant-brand-<suffix>` from `main`.

### Task 1.1: The `tenant_brands` migration

**Files:** `sql/deploy/tenant-brands.sql`, `sql/revert/tenant-brands.sql`, `sql/verify/tenant-brands.sql`, `sql/sqitch.plan`

- [ ] **Step 1:** Add the plan line after the current last line of `sql/sqitch.plan` (`tail -n 1` at the time of work), requiring it.
- [ ] **Step 2: Deploy**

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

- [ ] **Step 3:** **Revert** drops the table. **Verify** checks that the table and its CHECKs exist (`pg_constraint`), and that no row breaks the logo-triple rule.
- [ ] **Step 4:** Add the change to `@CHANGES` in `t/database/revert-round-trip.t`, in plan order. Run `make test-schema`.
- [ ] **Step 5: Run** `t/database/migrations-expand-only.t`, `t/database/migration-verification.t` and `t/database/revert-round-trip.t`. Expected: PASS.

### Task 1.2: Contrast and SVG helpers

**Files:** `lib/Registry/Brand/Contrast.pm`, `lib/Registry/Brand/Svg.pm`, `t/unit/brand-contrast.t`, `t/unit/brand-svg.t`

- [ ] **Step 1: Failing tests.**
  - **Contrast basics.** `ratio('#ffffff', '#000000') == 21`. `composite($rgba, $under)` flattens a translucent colour onto its background. Use the WCAG formula, the same maths as `contrastFailures` in `t/playwright/fixtures/ui-checks.js`.
  - **`accent_ok($hex)`** returns `{ accent, dark }` or dies naming the failed surface and its ratio. It applies the amended rule:
    1. the accent reaches ≥ 4.5 against the light card: `rgba(255,255,255,0.85)` composited over the light page background, both from `public/css/theme.css`;
    2. white text on the accent reaches ≥ 4.5;
    3. `dark` is the accent lightened in HSL steps until it reaches ≥ 4.5 against the dark card (`rgba(26,8,41,0.85)` over the dark page background), or it dies if lightening reaches white first.

    Test the default `#bf349a` (passes), `#f7e8f2` (fails rule 1), and a mid-tone that fails rule 2. Compute each candidate's ratios first and record them in the test, so no case is written for a colour that cannot pass or cannot fail.
  - **SVG.** `clean($svg)` parses with network, entity expansion and external DTD loading off, and walks an allowlist of SVG elements and attributes. It dies naming the first construct outside the allowlist, including:
    - `<script>`, `<foreignObject>`, `<style>`;
    - `style=` and `on*` attributes;
    - any `href` not starting with `#`;
    - `<!DOCTYPE` and `<!ENTITY`.

    A plain logo passes unchanged.
- [ ] **Step 2: Implement.**
  - Check `grep -i xml cpanfile.snapshot`. If no XML parser is present, add `XML::LibXML` to the `cpanfile` and regenerate the snapshot.
  - Add `libxml2-dev` to the `Dockerfile` apt lists and the `ci.yml` system dependencies in the same commit.
- [ ] **Step 3: Run both tests.** Expected: PASS.

### Task 1.3: `Registry::DAO::TenantBrand` and `Tenant->brand`

**Files:** `lib/Registry/DAO/TenantBrand.pm`, `lib/Registry/DAO/Tenant.pm`, `t/dao/tenant-brand.t`

- [ ] **Step 1: Failing test.**
  - With no row, `brand` returns `{ display_name => $tenant->name, logo_url => undef, accent => undef, accent_dark => undef }`.
  - `set_brand($db, { accent_color => '#f7e8f2' }, $user_id)` dies, naming the surface and the ratio.
  - `#bf349a` is stored, and `brand` returns it with its dark variant.
  - An SVG logo stores the cleaned bytes and its `logo_sha256`; `logo_url` is `/brand/logo/<sha>`.
  - `logo => undef` clears all three logo columns.
  - Each field falls back on its own.
  - A tenant-local admin (not in `registry.users`) can save.
- [ ] **Step 2: Implement** `TenantBrand` with its own `for_tenant` and `set` (an upsert on `tenant_id`). It has no `id` or `created_at`, so it uses neither `Object::find`'s default order nor `update`.
  - The accent goes through `accent_ok`; the dark variant is computed on read.
  - PNG and WebP are checked by magic bytes and size.
  - `Tenant->brand` and `Tenant->set_brand` delegate to it. `brand` never selects `logo`; `logo_bytes($db, $sha)` does.
- [ ] **Step 3: Run** the test and `t/unit/no-sql-outside-dao.t`. Expected: PASS.

### Task 1.4: The logo route, the CSP hook and the `brand` helper

**Files:** `lib/Registry.pm`, `lib/Registry/Controller/Brand.pm`, `docs/decisions/001-security-middleware-architecture.md`, `t/controller/brand-logo.t`

- [ ] **Step 1: Failing test**, on a tenant host (`local $ENV{REGISTRY_BASE_DOMAINS} = 'localhost'`, `Host: <slug>.localhost`, as `t/controller/admin-connections.t` does):
  - the current sha answers 200 with its type, `Cache-Control: public, max-age=31536000, immutable`, and `Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; sandbox`;
  - every other sha answers 404: stale, another tenant's, or unknown;
  - a tenant with no logo answers 404;
  - an ordinary page still carries the shared CSP.
- [ ] **Step 2:** In the `after_dispatch` hook (`lib/Registry.pm`, where it sets `Content-Security-Policy`), set the shared CSP only when the response has none. Add one line to ADR 001's security-headers section: a route may set a stricter CSP of its own.
- [ ] **Step 3:** `$c->brand`: the request tenant's `brand`, cached in the stash. The route is public and reads only the request tenant's row.
- [ ] **Step 4: Run.** Expected: PASS.

### Task 1.5: `/admin/brand`

**Files:** `lib/Registry.pm` (`$admin_only` group, route name `admin_brand`), `lib/Registry/Controller/Brand.pm`, `templates/admin/brand/index.html.ep`, `t/controller/admin-brand.t`

- [ ] **Step 1: Failing test.**
  - Admin GET answers 200; staff get 403.
  - A POST with a display name, an accent and a multipart logo saves all three.
  - A refused accent re-renders the form with status 400 and the DAO's message.
  - A 300KB file is refused.
- [ ] **Step 2: Implement.** Use design-system form classes and today's dashboard layout (PR 4 replaces it). Preview the accent on a sample button and a sample link, in both schemes.
- [ ] **Step 3: Run.** Expected: PASS.

### Task 1.6: Pages read the brand; "tenant" copy

**Files:** `templates/layouts/{dashboard,default,workflow}.html.ep`, `templates/index.html.ep`, `templates/registry-storefront/landing.html.ep`, `templates/tenant-signup/*.html.ep`, `templates/tenant-storefront/program-listing.html.ep`, a data migration, the tests named below

- [ ] **Step 1: Failing test** `t/controller/brand-on-every-layout.t`. On a tenant host with display name "Audit Arts", request one page per layout. Assert:
  - the display name is in `<title>` and the brand element;
  - "Tiny Art Empire" appears nowhere;
  - "Powered by Registry" is in the footer on the tenant host, and not on the platform host;
  - with an accent set, a `<style>` sets `--color-primary` to the accent, and the dark-scheme link/text token to `accent_dark`.
- [ ] **Step 2: Implement.**
  - Replace every literal brand name with the helper; render the logo as `<img>` with the display name as `alt`.
  - The accent sets `--color-primary` (button fills) in both schemes. `accent_dark` sets only the dark-scheme link and text token (`--color-link` in `theme.css`), because white text on it would fail.
  - `--color-primary-hover`, `-dark` and `-light` stay the design system's unless the builder checks each against its surface with `Contrast`.
- [ ] **Step 3: The platform's display name is data.** Seed the platform tenant's `tenant_brands` row ("Tiny Art Empire") in the Task 1.1 migration, as a second statement keyed on the platform tenant's id. `index.html.ep` and the registry storefront read it.
- [ ] **Step 4: Tests that assert the literal.** Run `grep -rn -i "tiny art empire" t` and read each hit. Change assertions to the fixture's display name. Leave fixture data, such as a tenant or project name, alone. Delete nothing.
- [ ] **Step 5: "tenant", not "studio".**
  - **Test first.** Write `t/unit/no-studio-copy.t`. It fails on the word "studio", except as part of "in-studio", in:
    - templates outside `%#` comments;
    - the `name`, `label`, `description` and `title` values of `workflows/*.y*ml`.
  - **Files.** Fix the templates, the YAML and the user-facing strings in `lib` (`grep -rn -i studio lib | grep -v -i in-studio`).
  - **Stored labels.** They are rows (`workflow_steps.label`), which the YAML no longer reaches, so add a data migration that updates the changed step labels and descriptions by workflow and step slug, in `registry` and in every tenant schema. Its verify fails while any such row still says "studio". `tenant-signup`'s "Your studio" (`workflows/tenant-signup.yml:17,23`) is one.
  - **Assertions.** Update every test that matches the old strings: `grep -rln -i "studio is live\|your studio\|create-studio" t`.
- [ ] **Step 6: Run** the wide run and `npx playwright test tenant-signup morgan lifecycle tenant-team`. Expected: all pass. Commit, push. PR 1 is done when perigrin merges it.

---

## PR 2: Guards and gates

### Task 2.1: Guard predicates and named guards

**Files:** `lib/Registry.pm` (`require_role`, `require_platform_admin`, `require_operator` and the `under` groups), `lib/Registry/Controller/Messages.pm`, `t/controller/guard-predicates.t`

- [ ] **Step 1: Failing test.** For admin, staff, parent and student on a tenant host, and the platform admin on the platform host:
  - `has_role(@roles)`, `is_platform_admin` and `is_operator` answer true or false and render nothing;
  - each `require_*` still renders today's refusal: 403 HTML or JSON, or the redirect to sign-in for an anonymous request (`require_auth`).
- [ ] **Step 2: Implement.**
  - `%GUARD` is a hash of named **predicates** (`admin_or_staff`, `admin`, `parent_admin_staff`, `platform_admin`, `operator`, ...).
  - Each `under` takes a rendering wrapper around one of them, `->to(cb => guarded('admin_or_staff'), nav_guard => 'admin_or_staff')`. `guarded` calls the predicate, and on false renders the refusal as `require_*` does.
  - Predicates never render; wrappers always render on refusal.
- [ ] **Step 3: Messages and the waitlist status page get `under` guards** with the roles their controllers admit today (`Controller/Messages.pm:16-27`). The controllers' own checks stay.
- [ ] **Step 4: Run** the test, `t/security/`, and the Messages and waitlist tests. Expected: PASS.

### Task 2.2: `requires_holding`

**Files:** `sql/deploy/workflow-requires-holding.sql` (+ revert, verify), `lib/Registry/DAO/Workflow.pm`, `workflows/platform-fee-refund-exception.yml`, `t/dao/workflow-requires-holding.t`

- [ ] **Step 1: Migration.** Loop over `registry` and every tenant schema with a `workflows` table, as `sql/deploy/workflow-roles-data.sql` does:
  1. `ADD COLUMN IF NOT EXISTS requires_holding text`;
  2. set it to `'operator'` on `platform-fee-refund-exception`;
  3. `CREATE OR REPLACE` `registry.copy_workflow` with the same body plus `requires_holding` in both column lists of its INSERT.

  **Verify** fails unless every `platform-fee-refund-exception` row has `'operator'`, and `pg_get_functiondef` of `copy_workflow` names `requires_holding`. **Revert** restores the previous function body and drops the column. Add it to `@CHANGES`. Run `make test-schema`.
- [ ] **Step 2: Failing test.**
  - A tenant provisioned after the migration has `'operator'` on its copy.
  - `from_yaml` on a new slug stores the value, and refuses one that names no resource (looked up through a DAO method).
  - `find` returns the field.
- [ ] **Step 3: Implement.** Add `field $requires_holding :param :reader = undef;` and parse it in `from_yaml` beside `roles` and `public`. Add `requires_holding: operator` to the YAML.
- [ ] **Step 4: Run** the test, `t/security/workflow-roles-cover-every-workflow.t`, `t/database/`. Expected: PASS.

### Task 2.3: The run gate, and `may_start_workflow`

**Files:** `lib/Registry.pm` (`require_workflow_role`), `t/security/operator-workflows-need-the-holding.t`, `t/controller/platform-fee-refund-exception.t`

- [ ] **Step 1: Failing test.** On a tenant host, a tenant admin's `GET /platform-fee-refund-exception` answers 403 (200 today). The platform admin's answers 200.
- [ ] **Step 2: Implement.**
  - Extract the decision in `require_workflow_role` for a fresh start into a non-rendering `$c->may_start_workflow($slug)`, which checks:
    - the row exists and is not disabled;
    - `roles` contains the tenant role, or the workflow is public;
    - `( Workflow->can_run($db, $wf, $runner) )[0]` (`can_run` returns a list, and its refusal string is true in scalar context);
    - if `requires_holding` is set, `Tenant->holds` for this tenant.
  - The gate calls it and renders on false.
  - Continuing a run keeps today's rule for a spent allowance.
- [ ] **Step 3:** In `t/controller/platform-fee-refund-exception.t`, the subtests "other tenant admin refused" and "platform admin acting as tenant refused" now expect 403 on the `GET`, not at the step. Their intent stays.
- [ ] **Step 4: Run** the test and the wide run. Expected: PASS.

### Task 2.4: HTMX fragments for every page

**Files:** `lib/Registry.pm`, `t/controller/htmx-fragments.t`

- [ ] **Step 1: Failing test.** `GET /admin/people` with `HX-Request: true` returns the page body without `<html>` or the layout. Without the header it returns the full page. With `HX-Boosted: true` it returns the full page.
- [ ] **Step 2: Implement** one hook that stashes `_htmx_fragment` for `HX-Request` without `HX-Boosted`, before rendering. The `layout` wrapper (`lib/Registry.pm:185-189`) then skips the layout. First check every existing `hx-get`/`hx-post` target that expects a full page (`grep -rn "hx-get\|hx-post\|hx-boost" templates`), and list them in the commit.
- [ ] **Step 3: Run** the test and the wide run. Expected: PASS. Commit, push. PR 2 is done when perigrin merges it.

---

## PR 3: Homes

### Task 3.1: The home step and home resolution

**Files:** `lib/Registry/DAO/WorkflowSteps/Home.pm`, `lib/Registry/DAO/Workflow.pm` (`home_for`), `t/dao/home-resolution.t`

`Registry::WorkflowStepClasses` admits every class shipped under `lib/Registry/DAO/WorkflowSteps/` (ADR 002), so a new step class needs no allowlist edit.

- [ ] **Step 1: Failing test.**
  - `Workflow->home_for($db, $role, $runner)` returns the lowest-`home_rank` workflow in the schema whose single step's `metadata.home_for` contains `$role` and which `may_start_workflow` admits, or undef.
  - Two homes claim `admin`, one with `requires_holding: operator` and rank 0. On a tenant without the holding the other wins; on the platform, the rank-0 home wins.
- [ ] **Step 2: Implement.**
  - `home_for` is a DAO method, so its `jsonb` query stays in `lib/Registry/DAO`.
  - `may_start_workflow` lives in the app; pass its answer in as a callback, or move its non-request parts into the DAO. The builder chooses; the test above decides.
  - `Home` is a step whose `prepare` hands the template its `menu` (metadata) and the run. It processes no input.
- [ ] **Step 3: Run.** Expected: PASS.

### Task 3.2: Thin page workflows

**Files:** `workflows/{people,payments,domains,connected-apps,messages,waitlist,brand,attendance,parent-dashboard,platform-tenants,platform-revenue,platform-usage,platform-runbook,platform-settings}.yml`, a template for each, `t/controller/page-workflows.t`

- [ ] **Step 1: Write each YAML.**
  - One step, class `Registry::DAO::WorkflowSteps::Home` with an empty menu, or a plain step if no metadata is needed.
  - Its `roles` match the roles its page's guard admits; the platform screens also carry `requires_holding: operator`, or the platform-admin rule their routes use.
  - The template embeds the page with `hx-get="<path>" hx-trigger="load"`, with a plain link as the no-JS fallback.
- [ ] **Step 2: Failing test.** For each page workflow, request it as every role its `roles` admit, then request the embedded path with `HX-Request` as that role. Both answer 200. A role its `roles` refuse gets 403 at the workflow.
- [ ] **Step 3: Import.** These are new slugs, so `workflow import registry` creates them; the platform holds them through `registry-run-right-at-import`. Tenants get them in Task 3.4.
- [ ] **Step 4: Run.** Expected: PASS.

### Task 3.3: The default homes

**Files:** `workflows/platform-dashboard.yml`, `workflows/staff-home.yml`, `workflows/family-home.yml`, their templates, a data migration for `admin-dashboard`, `t/controller/default-homes.t`

- [ ] **Step 1: New homes as YAML.** `platform-dashboard` (`home_for: [admin]`, `home_rank: 0`, `requires_holding: operator`), `staff-home` (`home_for: [staff]`) and `family-home` (`home_for: [parent]`), with the menus in the spec's table.
  - Each template embeds its panels from existing fragments:
    - the platform's tenants and revenue pages;
    - today's events (`/admin/dashboard` sections);
    - the parent dashboard's `upcoming_events` and `recent_attendance`.
  - The platform home's template links to `/platform/jobs`, which cannot be embedded.
- [ ] **Step 2: `admin-dashboard` becomes a home.** It already exists, so a data migration sets its step's metadata (`home_for: [admin]`, `home_rank: 10`, and the spec's menu) in `registry` and in every tenant schema. Its verify checks the metadata in each.
  - Also update the YAML, so a fresh database matches.
  - Keep its existing step class and panels.
  - Rendering its menu belongs to its template, through a shared partial `home/_menu.html.ep`, which every home uses.
- [ ] **Step 3: Failing test.** On a tenant that accepted Solo plus Task 3.4's version, and on the platform:
  - each default home renders, for its own role only, each menu entry that `may_start_workflow` admits;
  - each rendered entry starts, with no 403 and no 5xx;
  - submitting an entry's callcc form starts the target as a continuation, and completing the target returns to the home step (`Controller/Workflows.pm` continuation redirect).
- [ ] **Step 4: Run.** Expected: PASS.

### Task 3.4: Tenants get the new workflows

Under ADR 004 a tenant reaches a workflow only through a platform offer that grants it. The page workflows and `staff-home`/`family-home` need run rights in Solo; `platform-dashboard` and `platform-*` do not.

- [ ] **Step 1: Stop and ask perigrin** to approve publishing a new Solo version that adds these run rights and moves current holders onto it. It changes what every tenant holds. Do not continue without his go-ahead.
- [ ] **Step 2: Migration**, following `sql/deploy/retire-stale-workflows.sql`:
  - publish Solo's next version, the current version's terms plus the new run rights;
  - move active holders onto it;
  - reconcile tenant copies.

  Its verify fails unless every active Solo holder holds each new right and has a copy of each new workflow.
- [ ] **Step 3: Run** `t/database/`, the persona tests from Task 3.3, and the wide run. Expected: PASS.

### Task 3.5: Sign-in lands on the home

**Files:** `lib/Registry/Controller/Auth.pm` (`%HOME`, `_home`), `t/controller/sign-in-lands-on-home.t`

- [ ] **Step 1: Failing test.**
  - Each persona signs in and lands on their resolved home's URL.
  - A tenant that edits its own copy of `admin-dashboard`'s metadata so that `staff-home` is also `home_for: [admin]` with a lower rank lands its admins there. Configuration decides; no code changes.
- [ ] **Step 2: Implement.** `_home` resolves through `Workflow->home_for`; delete `%HOME`. With no home, `/`.
- [ ] **Step 3: Run** the test, `t/controller/` and the auth tests. Expected: PASS. Commit, push. PR 3 is done when perigrin merges it.

---

## PR 4: The shell

### Task 4.0: Edited tenant copies, before anything is removed

- [ ] **Step 1: A pre-check migration**, `shell-precheck`. It loops over `registry` and every tenant schema with `templates`, and `RAISE`s, stopping the deploy, listing each edited row that differs from the registry original and either:
  - names `layout 'dashboard'`, `layout 'default'` or `layout 'teacher'`; or
  - uses a class from `app.css` section 13.

  With no such rows it changes nothing.
- [ ] **Step 2:** Run it against a copy of production's template rows, obtained through perigrin. If it raises, stop and report. Nothing in Tasks 4.5 Steps 5-6 or 4.8 runs until it is clean.

### Task 4.1: The shell's CSS

**Files:** `public/css/app.css` (new section "18. PAGE SHELL"), `docs/design-system.md` ("Page shell")

- [ ] **Step 1: Base-first CSS**, with `min-width` layers at 768px and 1280px only, and tokens only.
  - Classes: `.shell`, `.shell-bar`, `.shell-brand`, `.shell-menu-button`, `.shell-sheet`, `.shell-group`, `.shell-link`, `.shell-main`, `.shell-footer`.
  - The bar is at most 56px under 768px and is sticky; the sheet is a `<dialog>`.
  - Touch targets are at least 44px.
- [ ] **Step 2:** Add an overflow-wrap class for the long URL on `/admin/connections` (173px overflow at 375px in the audit). Lay out radio and checkbox labels inline in workflow fieldsets.
- [ ] **Step 3:** Document the shell: anatomy, breakpoints, the brand tokens, and the rule that the menu comes from the viewer's home.

### Task 4.2: `layouts/app`, the menu partial, the sheet

**Files:** `templates/layouts/app.html.ep`, `templates/layouts/_menu.html.ep`, `public/js/components/nav-sheet.js`, `lib/Registry.pm` (`home_run` helper)

- [ ] **Step 1:** `app` merges the four layouts' heads: theme script, CSS, CSRF meta and injector, HTMX config, `content 'head'` and `'javascript'`, `data-layout`, and `enable_background_effects` / `no_container`.
- [ ] **Step 2: The bar.** The brand links to the viewer's home, or to `/` when signed out. Signed in, it shows the Menu button; signed out, "Sign in".
- [ ] **Step 3: The menu partial** renders the viewer's home menu, filtered by `may_start_workflow`.
  - Each entry is a `POST` form to the home run's callcc route, styled as a link. `home_run` finds or creates the viewer's run of their home, as `Workflows#_find_or_create_run` does for a single-step workflow, sharing that code rather than copying it.
  - The current entry gets `aria-current="page"`.
  - From 768px the groups render as dropdowns.
- [ ] **Step 4:** `nav-sheet.js` opens the dialog with `showModal()`, sets `aria-expanded`, closes on Escape, backdrop click and entry click, and returns focus. With no JS the menu renders inline.

### Task 4.3: The 403 page

**Files:** `templates/errors/forbidden.html.ep`, `lib/Registry.pm` (the guard wrappers and `require_*`), `t/controller/forbidden-page.t`

- [ ] **Step 1: Failing test.** Staff `GET /admin/billing` answers 403 with the shell, a heading saying what was refused, and a link to their home. JSON and `X-Requested-With` requests get `{"error":"Forbidden"}`. Anonymous requests are redirected to sign-in, as today.
- [ ] **Step 2: Implement**, and update `t/priceops/day-one.t`'s `content_is('Forbidden')` assertions to the page.

### Task 4.4: The workflow layout extends the shell

**Files:** `templates/layouts/workflow.html.ep`, `t/controller/workflow-layout.t`

- [ ] **Step 1:** `% extends 'layouts/app'`. Keep the header, the progress component, the `navigation` block and `data-layout="workflow"`.
- [ ] **Step 2:** `t/controller/workflow-layout.t` asserts `body[data-layout="workflow"]`, `main[data-component="workflow-container"]`, the `workflow-progress.js` tag and the title. Keep the first three. The title becomes the platform's display name. Add assertions for the bar.

### Task 4.5: Move every template onto the shell

**Files:** the 135 templates found by `grep -rlE "(layout|extends) '?(layouts/)?(dashboard|default|workflow)" templates`, `templates/platform/*`, `t/unit/no-utility-classes.t`

- [ ] **Step 1: Test first.** `t/unit/no-utility-classes.t` holds `@MOVED` and fails if a moved template uses a class defined in `app.css` section 13. It parses that section's selectors from its heading to section 14's. `.hidden` is section 14 (a state class scripts toggle) and is not flagged. The test also fails if a moved template names a layout other than `app` or `workflow`.
- [ ] **Step 2: Move the templates in batches, one commit each:**
  1. `admin/*`
  2. `admin-dashboard/*`
  3. `teacher/*`
  4. `parent_dashboard/*`
  5. `messages/*`
  6. `waitlist/*`
  7. `auth/*`
  8. `oauth/*`
  9. `platform/*`: drop `platform/_nav`; `t/security/platform-nav.t` now asserts the shell on every platform route
  10. `locations`, `terms`, `not_found`, `exception*`, `workflow-not-included`
  11. the storefronts and `index`
  12. the workflow step templates (helper classes only)

  For each batch: switch the layout, swap the helper classes, add the files to `@MOVED`, and run their controller tests.
- [ ] **Step 3:** The storefronts and the landing page keep `no_container` and background effects.
- [ ] **Step 4: Update the tests pinned to what is removed**, before removing it:
  - `t/css/structure.t`, which opens `layouts/teacher.html.ep`;
  - `t/frontend/js-fixes.t`, which reads all four layouts;
  - `t/css/layout-fixes.t`, which asserts `nav.workflow-nav`;
  - `t/css/style.t`, which asserts `.teacher-` and helper patterns;
  - `t/controller/staff-account-creation.t`, `t/user-journeys/jordan/01-admin-dashboard.t`, `t/user-journeys/amara/01-attendance.t`, `t/controller/platform-usage.t`, `t/security/platform-cli-has-admin-screen.t` and `t/controller/dashboard-navigation.t`, which assert the old nav markup;
  - PR 2's `guard-predicates.t` HTML shape.

  Find the rest with `grep -rln "dashboard-nav\|workflow-nav\|workflow-logo\|teacher-\|platform/_nav\|layouts/\(dashboard\|default\|teacher\)" t`. Each keeps its intent against the shell.
- [ ] **Step 5:** After Task 4.0 is clean, remove `layouts/dashboard`, `layouts/default`, `layouts/teacher` and their `app.css` rules.
- [ ] **Step 6:** Before deleting section 13, check `grep -rn "classList\|className" public/js templates` for any section-13 class a script toggles, and move it to section 14 if found. Then delete section 13, and make `@MOVED` every template.

### Task 4.6: Background workflows answer 404 in a browser

**Files:** `workflows/attendance-check.yml`, `workflows/entitlement-stripe-move.yml`, `lib/Registry/Controller/Workflows.pm`, `t/controller/background-workflow-404.t`

- [ ] **Step 1: Failing test.** As admin, `GET /attendance-check` answers 404 (500 today), and so does `/entitlement-stripe-move`.
- [ ] **Step 2: Implement.** Mark both workflows as background. `workflows` has no metadata column, so put `background: true` in the first step's `metadata`: in the YAML, and by data migration for existing rows in every schema. `/:workflow` GET answers 404 for such a workflow. Its job keeps starting it, since jobs do not come through the route.

### Task 4.7: Shell tests

**Files:** `t/controller/dashboard-navigation.t` (rewrite), `t/playwright/shell.spec.js`

- [ ] **Step 1:** Rewrite `t/controller/dashboard-navigation.t`. For each persona, the rendered menu equals the home's metadata menu filtered by `may_start_workflow`, read from the database, with no literal link list.
- [ ] **Step 2:** `shell.spec.js` runs on a tenant host signed up through the funnel, for admin, staff and parent at 375×812, and for the platform admin on the platform host. It checks:
  - the bar is at most 56px;
  - the Menu opens and closes with focus handled;
  - every menu entry answers below 400 when submitted;
  - the display name shows;
  - overflow is zero at 375, 768, 1280 and 1920;
  - `captureScreens` runs at each step.
- [ ] **Step 3:** Update the specs that select old nav markup (`grep -rln "dashboard-nav\|workflow-logo" t/playwright`) to select by role and name after opening the Menu.

### Task 4.8: Removed layouts in tenant schemas

- [ ] **Step 1:** After Task 4.0 is clean, a data migration deletes the unedited `layouts/dashboard`, `layouts/default` and `layouts/teacher` rows in `registry` and every tenant schema. Its verify checks that none remain.
- [ ] **Step 2: Run** the wide run and the full Playwright suite. Expected: all pass. Commit, push. PR 4 is done when perigrin merges it.

---

## PR 5: Students

### Task 5.1: Remove the phantom `instructor` role

- [ ] `grep -rn instructor lib templates t`. Remove it from each role regex, in `Controller/Messages.pm`, `templates/messages/show.html.ep` and `started_by`. Run the Messages tests and `t/security/`.

### Task 5.2: Students on the family home

A student's own bookings are entitlements with `holder_user_id` equal to the student's user id. There is no `enrollments` table: it was dropped in `drop-old-after-school-tables`. No user account is linked to a family member, so a booking a parent made for a child stays the parent's.

- [ ] **Step 1: Failing test** `t/controller/student-home.t`, on a tenant host. Seed a parent with a child, the child's booking and a pay link, and a student holding one entitlement of their own.
  - The student lands on `family-home`, and its panels show exactly their booking.
  - Neither that student nor a second student sees the child's booking or the parent's pay link.
  - The student reads only messages whose recipient is their user id. Add the student case in `lib/Registry/DAO/Message.pm`, which fetches with `recipient_type = 'parent'` today.
- [ ] **Step 2: Implement.**
  - Add `student` to the family guards (Task 2.1) and to `family-home`'s `home_for`. The latter is a data migration, as in Task 3.3 Step 2.
  - Scope the family panels' DAO calls by holder for students.
  - Composing messages stays staff-only.
- [ ] **Step 3:** Add the student to `shell.spec.js` and to the persona tests. Run the wide run. Commit, push. PR 5 is done when perigrin merges it.

---

## PR 6: Coverage and journeys

### Task 6.1: Coverage by tags, proven at run time

- [ ] **Step 1: In `t/playwright/fixtures/base.js`.**
  - A test declares coverage with Playwright tags, `@journey:<workflow-slug>` and `@route:<route-name>`.
  - The fixture records every main-frame navigation, and after the test fails it unless each tag was visited:
    - a `@journey` tag counts when a recorded path is `/<slug>` or one of its steps;
    - a `@route` tag counts when a recorded path matches the route's pattern, with each `:placeholder` matching one segment.
- [ ] **Step 2:** `t/security/every-route-has-a-journey.t` collects every workflow slug and every GET route. It excludes fragment routes, `/.well-known/*`, `/mcp`, `/brand/logo/:sha` and redirect-only routes. Each remaining item needs a tag in some spec, or an entry in `t/playwright/journey-exclusions.json` with a reason. A tag or exclusion naming nothing also fails. Bracket it: removing one tag in a scratch copy turns it red.
- [ ] **Step 3: Seed the exclusions:**
  - `attendance-check` and `entitlement-stripe-move` (background);
  - `registry-storefront` (served at `/` on the platform host);
  - the four older program-* workflows (to be retired; no journeys).
- [ ] **Step 4:** Tag the existing specs with what they drive. What the test still reports is the gap list, computed rather than typed.

### Task 6.2: Journeys on tenant hosts

- [ ] **Step 1: Shared helpers in `journey_helpers.js`.**
  - Extract `signUpTenant(page, testDB, state)` from `morgan.spec.js`, and make `morgan.spec.js` use it.
  - Add `seedFamily(testDB, slug)`: a parent with a child, and a student, each added to the tenant with their role.
- [ ] **Step 2: One journey per gap.** Each starts from the persona's home menu at 375px, carries its tag, asserts its result in the database, and calls `captureScreens` at each step.
- [ ] **Step 3: The fixture checks every journey's menu.** After each signed-in test, it opens the Menu and submits nothing, but requests each entry's target as that persona. It fails on any status of 400 or above.
- [ ] **Step 4: The fixture checks the host.**
  - It fails a test that signs in on the platform host (`127.0.0.1:3001`) unless the spec is listed in `t/playwright/platform-journeys.json` with a reason saying the journey is about the platform.
  - The specs to move are exactly those it fails on its first run. List them in the PR description, then move each to a tenant host with `signUpTenant`, seeding the tenant's schema.
- [ ] **Step 5: Run** the full Playwright suite and the wide run. Expected: all pass, with only the seeded exclusions and any perigrin approves.
- [ ] **Step 6: Re-run the audit.** Use `UI_SCREENSHOTS=<dir>`, then `node t/playwright/screens-report.js <dir>`. Expect zero overflow, and a bar of at most 56px at phone width, on every screen. Publish the contact sheet to perigrin. Commit, push. PR 6 is done when perigrin merges it.

---

## Out of scope

- A visual editor for homes and menus; tenants edit their copies with the existing tools.
- A panel catalogue for dashboards.
- Retiring the older program-* workflows (separate issue).
- pvm bugs #785, #786 and #787.
- Any theme beyond name, logo and accent.
