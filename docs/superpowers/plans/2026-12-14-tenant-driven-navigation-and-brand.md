# Tenant-Configured Navigation and Brand Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Each tenant's UI is its own configuration of homes and menus, set by the operator. Every page is navigable on a 375px phone and shows the brand of the tenant whose host it is. No menu entry can refuse the person it is shown to, and no tenant-authored row reaches a page whose authority is not the tenant's.

**Decision:** `docs/decisions/008-tenant-driven-navigation-and-brand.md` (accepted). **Spec:** `docs/superpowers/specs/2026-12-14-tenant-driven-navigation-and-brand-design.md`. **Security issue:** #566. Audit: https://claude.ai/artifact/CK72WQkfbtRyFwCjru21Pe.

**Architecture:** Seven PRs, each off `main`, each merged with a merge commit before the next starts. Each leaves `main` green and shippable.

1. Brand, with edge-cached logos.
2. Gates and authority: guard predicates, `requires_holding`, `may_start_workflow`, the requester passed to landing pages, the #566 fix, HTMX fragments.
3. Pages as landing pages of held workflows, the platform's thin workflows, and old routes redirected.
4. Homes: resolution, the defaults on workflows tenants already hold, sign-in, the operator CLI, the way back. No Solo version.
5. The shell: one mobile-first layout whose menu is the viewer's home menu, the 403 page, every template moved onto it.
6. Students on the family home.
7. The coverage test and the missing tenant-host journeys.

**Tech Stack:** Perl 5.42 (pvm), Object::Pad, Mojolicious, Mojo::Pg, PostgreSQL, Sqitch, HTMX, Playwright, `prove`.

## Global Constraints

Every task implicitly includes these.

- **100% pass rate, pristine output.** No skips, no TODO tests, no new warnings. A failing test you did not expect is a stop-and-report, not a skip.
- **No mocks of Registry's own code.** Third-party HTTP (Stripe) only.
- **No SQL outside `lib/Registry/DAO/`.** That covers controllers, plugins, commands, `Registry.pm` and templates. `t/unit/no-sql-outside-dao.t` enforces it, and its allowlist may only shrink.
- **Migrations expand only.** New tables, nullable columns, functions, indexes and data changes. `t/database/migrations-expand-only.t` enforces it. Verify scripts check the data a change leaves, not just its structure (`deploy.verify` is on). Every new change goes into `@CHANGES` in `t/database/revert-round-trip.t`, in plan order.
- **A YAML change reaches no deployed workflow by itself.**
  - `from_yaml` returns an existing workflow untouched.
  - Tenant copies come from `registry.copy_workflow`, which names its columns.
  - A held tenant copy is never refreshed (`Tenant->_reconcile_tenant`).

  So every change to an existing workflow, step label or step metadata ships with a data migration, as `sql/deploy/rebuild-stale-location-management.sql` and `sql/deploy/tenant-signup-checks-place.sql` do. A data migration that changes a default skips tenant copies that differ from the previous default (ADR 008 decision 1).
- **Templates are also stored in the database.** `Mojolicious::Plugin::DBTemplates` serves the request tenant's row when one exists, and that row shadows the file; with no row the file renders.
  - Tenants get template rows only for templates linked to a step of a workflow they copied, and linking depends on import order: production (`docker-entrypoint.sh`) and `make reset` import workflows first, app boot (`lib/Registry.pm`, `before_server_start`) imports templates first. Layouts are never copied. Do not assume a tenant has, or lacks, a given row; tests that need one create it.
  - Deployment refreshes unedited tenant copies (`Template->refresh_tenant_copies`); edited copies are left alone.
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
- **Line numbers** are from `4c11b87`. Re-find each by content before editing.
- **Commits.** End every commit message with the session's attribution lines. Push the branch; open a PR only when perigrin asks.

## Owner rulings this plan depends on

All are recorded in ADR 008: the UI configured from existing primitives; the operator configuring it for now; pages on held workflows, with domains, connected apps, brand and messages left as routes reached from home panels (amendment, 2026-12-15); menu entries as plain links to landing pages; the host choosing the brand; the amended accent rule; the shell; teacher as staff; students on the family home.

**Two points are the author's reading, which perigrin may overrule:**
- a student's own bookings are the entitlements they hold (Task 6.2);
- the default homes live on workflows tenants already hold (`admin-dashboard` for admin and staff, the storefront for families), so this plan publishes no Solo version.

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

-- The platform's display name is data, not a literal in templates.
INSERT INTO registry.tenant_brands (tenant_id, display_name)
VALUES ('00000000-0000-0000-0000-000000000000', 'Tiny Art Empire')
ON CONFLICT (tenant_id) DO NOTHING;

COMMIT;
```

- [ ] **Step 3:** **Revert** drops the table. **Verify** checks that the table and its CHECKs exist (`pg_constraint`), that no row breaks the logo-triple rule, and that the platform's row exists.
- [ ] **Step 4:** Add the change to `@CHANGES`. Run `make test-schema`.
- [ ] **Step 5: Run** `t/database/migrations-expand-only.t`, `t/database/migration-verification.t` and `t/database/revert-round-trip.t`. Expected: PASS.

### Task 1.2: Contrast and SVG helpers

**Files:** `lib/Registry/Brand/Contrast.pm`, `lib/Registry/Brand/Svg.pm`, `t/unit/brand-contrast.t`, `t/unit/brand-svg.t`

- [ ] **Step 1: Failing tests.**
  - **Contrast basics.** `ratio('#ffffff', '#000000') == 21`. `composite($rgba, $under)` flattens a translucent colour onto its background. Use the WCAG formula, the same maths as `contrastFailures` in `t/playwright/fixtures/ui-checks.js`.
  - **`accent_ok($hex)`** returns `{ accent, dark }` or dies naming the failed surface and its ratio (ADR 008 decision 6):
    1. the accent reaches ≥ 4.5 against the light card: `rgba(255,255,255,0.85)` composited over the light page background, both from `public/css/theme.css`;
    2. white text on the accent reaches ≥ 4.5;
    3. `dark` is the accent lightened in HSL steps until it reaches ≥ 4.5 against the dark card (`rgba(26,8,41,0.85)` over the dark page background), or it dies if lightening reaches white first.

    Test the default `#bf349a` (passes), `#f7e8f2` (fails rule 1), and a mid-tone that fails rule 2. Compute each candidate's ratios first and record them in the test, so no case is written for a colour that cannot pass or cannot fail.
  - **SVG.** `clean($svg)` parses with network, entity expansion and external DTD loading off, and walks an allowlist of SVG elements and attributes. It dies naming the first construct outside the allowlist, including `<script>`, `<foreignObject>`, `<style>`, `style=` and `on*` attributes, any `href` not starting with `#`, `<!DOCTYPE` and `<!ENTITY`. A plain logo passes unchanged.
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
  - An SVG logo stores the cleaned bytes and its `logo_sha256`; `logo_url` is `/brand/logo/<sha>.svg` (`.png`, `.webp` for the others). The extension is what lets Render's edge cache treat it as a static file type.
  - `logo => undef` clears all three logo columns.
  - Each field falls back on its own.
  - A tenant-local admin (not in `registry.users`) can save.
- [ ] **Step 2: Implement** `TenantBrand` with its own `for_tenant` and `set` (an upsert on `tenant_id`). It has no `id` or `created_at`, so it uses neither `Object::find`'s default order nor `update`.
  - The accent goes through `accent_ok`; the dark variant is computed on read.
  - PNG and WebP are checked by magic bytes and size.
  - `Tenant->brand` and `Tenant->set_brand` delegate to it. `brand` never selects `logo`; `logo_bytes($db, $sha)` does.
- [ ] **Step 3: Run** the test and `t/unit/no-sql-outside-dao.t`. Expected: PASS.

### Task 1.4: The logo route, the CSP hook, the `brand` helper, edge caching

**Files:** `lib/Registry.pm`, `lib/Registry/Controller/Brand.pm`, `docs/decisions/001-security-middleware-architecture.md`, `render.yaml` or `docs/deployment` notes, `t/controller/brand-logo.t`

- [ ] **Step 1: Failing test**, on a tenant host (`local $ENV{REGISTRY_BASE_DOMAINS} = 'localhost'`, `Host: <slug>.localhost`, as `t/controller/admin-connections.t` does):
  - `GET /brand/logo/<sha>.<ext>` for the current sha answers 200 with its type, `Cache-Control: public, max-age=31536000, immutable`, and `Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; sandbox`;
  - the response carries **no `Set-Cookie`**, for an anonymous request and for a signed-in one (Render does not edge-cache a response that sets a cookie);
  - every other sha answers 404: stale, another tenant's, or unknown; so does a wrong extension;
  - a tenant with no logo answers 404;
  - an ordinary page still carries the shared CSP.
- [ ] **Step 2:** In the `after_dispatch` hook (`lib/Registry.pm`, where it sets `Content-Security-Policy`), set the shared CSP only when the response has none. Add one line to ADR 001's security-headers section: a route may set a stricter CSP of its own.
- [ ] **Step 3: The route never touches the session.** Mount it before anything that reads or writes `$c->session` (or mark it so the session hook skips it), and confirm with the `Set-Cookie` assertion. It is public and reads only the request tenant's row.
- [ ] **Step 4:** `$c->brand`: the request tenant's `brand`, cached in the stash.
- [ ] **Step 5: Edge caching.** Check whether the Render Blueprint spec supports the web-service edge-caching setting. If it does, enable it for `registry-app` in `render.yaml`; if not, add the manual step (dashboard → `registry-app` → Edge Caching, static file types) to the deploy notes and the PR description. A deploy purges the cache, so nothing else is needed for invalidation; the content-hash URL covers logo changes between deploys.
- [ ] **Step 6: Run.** Expected: PASS.

### Task 1.5: `/admin/brand`

**Files:** `lib/Registry.pm` (`$admin_only` group, route name `admin_brand`), `lib/Registry/Controller/Brand.pm`, `templates/admin/brand/index.html.ep`, `t/controller/admin-brand.t`

It stays a route (ADR 008 amendment), reached from the admin home's Settings panel (Task 4.3).

- [ ] **Step 1: Failing test.**
  - Admin GET answers 200; staff get 403.
  - A POST with a display name, an accent and a multipart logo saves all three.
  - A refused accent re-renders the form with status 400 and the DAO's message.
  - A 300KB file is refused.
- [ ] **Step 2: Implement.** Use design-system form classes and today's dashboard layout (PR 5 replaces it). Preview the accent on a sample button and a sample link, in both schemes.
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
  - The accent sets `--color-primary` (button fills) in both schemes. `accent_dark` sets only the dark-scheme link and text token (`--color-link`), because white text on it would fail.
  - `--color-primary-hover`, `-dark` and `-light` stay the design system's unless the builder checks each against its surface with `Contrast`.
- [ ] **Step 3: Tests that assert the literal.** Run `grep -rn -i "tiny art empire" t` and read each hit. Change assertions to the fixture's display name. Leave fixture data, such as a tenant or project name, alone. Delete nothing.
- [ ] **Step 4: "tenant", not "studio".**
  - **Test first.** Write `t/unit/no-studio-copy.t`. It fails on the word "studio", except as part of "in-studio", in templates outside `%#` comments, and in the `name`, `label`, `description` and `title` values of `workflows/*.y*ml`.
  - **Files.** Fix the templates, the YAML and the user-facing strings in `lib` (`grep -rn -i studio lib | grep -v -i in-studio`).
  - **Stored labels.** They are rows (`workflow_steps`), which the YAML no longer reaches, so add a data migration that updates the changed step labels and descriptions by workflow and step slug, in `registry` and in every tenant schema. Its verify fails while any such row still says "studio". `tenant-signup`'s "Your studio" is one.
  - **Assertions.** Update every test that matches the old strings: `grep -rln -i "studio is live\|your studio\|create-studio" t`.
- [ ] **Step 5: Run** the wide run and `npx playwright test tenant-signup morgan lifecycle tenant-team`. Expected: all pass. Commit, push. PR 1 is done when perigrin merges it.

---

## PR 2: Gates and authority

### Task 2.1: Guard predicates and named guards

**Files:** `lib/Registry.pm` (`require_role`, `require_platform_admin`, `require_operator` and the `under` groups), `lib/Registry/Controller/Messages.pm`, `t/controller/guard-predicates.t`

- [ ] **Step 1: Failing test.** For admin, staff, parent and student on a tenant host, and the platform admin on the platform host:
  - `has_role(@roles)`, `is_platform_admin` and `is_operator` answer true or false and render nothing;
  - each `require_*` still renders today's refusal: 403 HTML or JSON, or the redirect to sign-in for an anonymous request (`require_auth`).
- [ ] **Step 2: Implement.**
  - `%GUARD` is a hash of named **predicates** (`admin_or_staff`, `admin`, `parent_admin_staff`, `platform_admin`, `operator`, ...).
  - Each `under` takes a rendering wrapper around one of them, `->to(cb => guarded('admin_or_staff'))`. `guarded` calls the predicate, and on false renders the refusal as `require_*` does.
  - Predicates never render; wrappers always render on refusal. The predicates take the requester explicitly, so step and landing code (Task 2.4) can call them without a controller.
- [ ] **Step 3: Messages and the waitlist status page get `under` guards** with the roles their controllers admit today. The controllers' own checks stay.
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

### Task 2.4: Authority in the page (issue #566)

**Files:** `lib/Registry/Controller/Workflows.pm` (`index`, the landing path), the step classes the audit names, `t/security/tenant-authored-slug-gains-nothing.t`, `t/security/landing-templates-fetch-nothing.t`, a short audit note in the PR description

The gate reads the tenant's own row, and a tenant admin can author a row under any slug (`workflow-creation`, `CreateWorkflow`), so the gate alone cannot protect a page whose authority is not the tenant's (ADR 008 decision 3).

- [ ] **Step 1: Audit.** List every shipped `<slug>/index` template and every step class whose page a tenant-authored workflow could render, and for each: what it reads, and whose authority it needs (tenant, platform, cross-tenant). Today that is at least `tenant-signup` and `user-creation`'s landing pages and every step class (ADR 002 admits all of `lib/Registry/DAO/WorkflowSteps/`). Record the table in the PR description; it sets Step 4's scope.
- [ ] **Step 2: Failing test** `t/security/tenant-authored-slug-gains-nothing.t`. On a tenant host, a tenant admin authors a workflow under `tenant-signup` through `workflow-creation` (the #566 probe). `GET /tenant-signup` as that admin answers 403, not 200, **both** with the probe's first-step class (`SignupPlace`) **and** with the base `Registry::DAO::WorkflowStep` (the row picks the class, so a check in the class alone is skipped: round 1, A1/C1). Repeat for each platform-authority page the audit lists. A tenant's own workflow under a slug registry lacks still runs (ADR 004(b), as `t/dao/can-run.t` pins).
- [ ] **Step 3: Tell landing pages who is asking.** `Workflows#index` passes the requester (user, tenant role, tenant) to `landing_data` as a named argument; `SignupPlace->landing_data` accepts it. A `landing_data` (or step `prepare`) may return a refusal, which the controller renders as 403 through the Task 2.1 wrapper's refusal page.
- [ ] **Step 4: Check authority where the page is produced.** The page is chosen by slug (`Workflows#index` renders `<slug>/index`; a run renders `<slug>/<step>`), while the class is chosen by the tenant's row, so the authority is declared by the shipped **template**, which tenants cannot edit: a platform or cross-tenant template's first line calls a helper, `% page_requires 'operator';` (or `'platform_host'` for `tenant-signup`), which renders the Task 2.1 refusal and stops. The step class's `landing_data` and `prepare`/`process` also check the requester with the Task 2.1 predicates, as data protection. Routes that also serve the page keep their guards (extending `f29d4ef`). A test fails if a template the audit marks platform or cross-tenant lacks the declaration.
- [ ] **Step 5: Landing templates fetch nothing.** `t/security/landing-templates-fetch-nothing.t` fails if an `index` template (or a template a step renders) calls `dao`, `$db` or a DAO class directly. Move any such fetch into its step's `landing_data`/`prepare`.
- [ ] **Step 6: Run** both tests, `t/security/`, `t/dao/can-run.t` and the wide run. Expected: PASS. Close #566 from the PR description ("Fixes #566").

### Task 2.5: HTMX fragments for every page

**Files:** `lib/Registry.pm`, `t/controller/htmx-fragments.t`

- [ ] **Step 1: Failing test.** A landing page (`GET /user-creation`) and an `extends`-based page (`GET /admin/people`) each, with `HX-Request: true`, return the page body without `<html>` or the layout. Without the header they return the full page. With `HX-Boosted: true` they return the full page.
- [ ] **Step 2: Implement** one hook that stashes `_htmx_fragment` for `HX-Request` without `HX-Boosted`, before rendering. The `layout` wrapper skips the layout, and the fragment path also skips `extends` (today only `% layout` is skipped). First check every existing `hx-get`/`hx-post` target that expects a full page (`grep -rn "hx-get\|hx-post\|hx-boost" templates`), and list them in the commit.
- [ ] **Step 3: Run** the test and the wide run. Expected: PASS. Commit, push. PR 2 is done when perigrin merges it.

---

## PR 3: Pages as landing pages

A menu entry is a plain link to `/<slug>`. A page is a workflow with an `index` template: its landing page renders and no run starts (ADR 008 decision 2).

**Held workflows only, for tenants.** Every new workflow a tenant needs is a run right, and under ADR 004 a new right means a new Solo version. So a page becomes the landing page of a workflow tenants already hold; a tenant page no held workflow fronts (domains, connected apps, brand, messages) stays a route, reached from a home panel (ADR 008 amendment, 2026-12-15). Only the platform gets thin new workflows.

### Task 3.1: People becomes `user-creation`'s landing page

**Files:** `templates/user-creation/index.html.ep`, `lib/Registry/DAO/WorkflowSteps/PeopleLanding.pm` (new), `workflows/user-creation.yml`, `sql/deploy/user-creation-people-landing.sql` (+ revert, verify), `lib/Registry.pm` (redirect), `t/controller/people-landing.t`

- [ ] **Step 1: Failing test.** As admin on a tenant host, `GET /user-creation` lists the tenant's people (as `/admin/people` does today) and offers "Add a user", which starts the run. `GET /admin/people` redirects (302) to `/user-creation`. Staff get what the `user-creation` row's `roles` admit.
- [ ] **Step 2: Implement.** `user-creation`'s first step (`landing`) is the base `Registry::DAO::WorkflowStep` today, which has no `landing_data`. Add `PeopleLanding` (a `WorkflowStep` subclass) whose `landing_data` returns the people list through the DAO the people page uses today, checking the requester (Task 2.4). Set it in the YAML, and add a data migration that sets that step's `class` in `registry` and every tenant schema where it is still the base class; its verify fails while any such row keeps the base class. The test seeds a tenant copy with the old class before the migration, so it cannot pass on a fresh import alone. The template renders only what it is given. Replace the old route's action with a redirect.
- [ ] **Step 3: Run** the test and the tests that request `/admin/people`. Expected: PASS.

### Task 3.2: Payments becomes `offer-publishing`'s landing page

**Files:** `templates/offer-publishing/index.html.ep`, `lib/Registry/DAO/WorkflowSteps/CreateResource.pm` (`landing_data`), `lib/Registry.pm` (redirect), `t/controller/payments-landing.t`

- [ ] **Step 1: Failing test.** As admin on a tenant host, `GET /offer-publishing` shows the Stripe account's status (as `/admin/billing` does today, with its connect and refresh actions), the tenant's published offers, and "Publish an offer", which starts the run. Staff get 403 (`roles: [admin]`). `GET /admin/billing` redirects to `/offer-publishing`; `/admin/billing/refresh` and `/admin/billing/return` stay routes, and `/admin/billing/return` now returns to `/offer-publishing`.
- [ ] **Step 2: Implement.** `CreateResource->landing_data` returns the account status and offers through the DAOs `StripeConnect#index` and the offer pages use today. The `StripeConnect` actions keep their routes and guards.
- [ ] **Step 3: Run** the test, the Stripe Connect controller tests and the offer-publishing tests. Expected: PASS.

### Task 3.3: Pages that become home panels

**Files:** none new in this PR; the list is recorded for PR 4.

The teacher page (`/teacher/`), the parent dashboard (`/parent/dashboard`) and the waitlist pages are not menu pages: they become panels of the homes PR 4 configures (today's events with links to `/teacher/attendance/:event_id`; the parent dashboard's fragments; `admin_dashboard_waitlist_management` and waitlist status). Their redirects ship with the homes in Task 4.3, so no route points nowhere in between.

### Task 3.4: The platform's thin page workflows

**Files:** `workflows/{platform-tenants,platform-revenue,platform-usage,platform-runbook,platform-settings}.yml`, `templates/<slug>/index.html.ep` for each, a `landing_data` per page, `lib/Registry.pm` (redirects), `t/controller/page-workflows.t`

- [ ] **Step 1: Write each YAML.** One step; `roles` match the roles its current route admits. Each page keeps its route's authority (round 2, F1; `t/security/operator-right.t` pins it): `platform-revenue` and `platform-usage` carry `requires_holding: operator`; `platform-tenants`, `platform-runbook` and `platform-settings` are platform-admin pages and carry none. A step that needs page data gets a `landing_data` that fetches it through the DAO the current controller uses, and checks the requester where the page's authority is not the tenant's (all `platform-*`).
- [ ] **Step 2: Move each page.** The current template's body becomes `templates/<slug>/index.html.ep`, rendering only `landing_data`'s values. Forms on the page post to their existing routes; those stay.
- [ ] **Step 3: Redirect the old GET routes** (`/platform/*` → `/platform-*`). `/platform/jobs` (Minion) stays a route. `/admin/domains`, `/admin/connections`, `/admin/brand` and `/messages` stay routes, unchanged here.
- [ ] **Step 4: Failing test.** For each page workflow: every role its `roles` admit gets 200 and no run is created; a role it refuses gets 403; with `HX-Request` it returns a fragment; the old route redirects. For each `platform-*` page, a tenant admin who authors a row under its slug, with any first-step class, gets 403 (Task 2.4's test gains these slugs; revenue and usage templates carry `page_requires 'operator'`, tenants, runbook and settings `page_requires 'platform_admin'`). With the operator right revoked, `t/security/operator-right.t` holds unchanged.
- [ ] **Step 5: Import, and never copy.** These are new slugs, so `workflow import registry` creates them; the platform holds them through `registry-run-right-at-import`. Add each, and `platform-dashboard` (Task 4.3), to `%NOT_COPIED` in `lib/Registry/WorkflowDivergence.pm`, the list provisioning and reconcile read (`Tenant.pm`), so tenants never get them and `t/priceops/solo-lists-every-shipped-workflow.t` and `t/dao/workflow-divergence.t` stay green without a Solo version.
- [ ] **Step 6: Update the tests that request the old routes** to follow the redirect or request the new path; each keeps its intent. Run the test and the wide run. Expected: PASS. Commit, push. PR 3 is done when perigrin merges it.

---

## PR 4: Homes

### Task 4.1: Home resolution, and the home step for the platform

**Files:** `lib/Registry/DAO/WorkflowSteps/Home.pm` (used only by `platform-dashboard`), `lib/Registry/DAO/Workflow.pm` (`homes_for_role`), `lib/Registry.pm` (`home_for` helper), `t/dao/home-resolution.t`, `t/controller/home-resolution.t`

`Registry::WorkflowStepClasses` admits every class shipped under `lib/Registry/DAO/WorkflowSteps/` (ADR 002), so a new step class needs no allowlist edit.

- [ ] **Step 1: Failing tests.**
  - `Workflow->homes_for_role($db, $role)` returns the schema's workflows whose first step's `metadata.home_for` contains `$role`, ordered by `home_rank` then slug.
  - `$c->home_for` returns the first of those that `may_start_workflow` admits, or undef. Two homes claim `admin`: one with `requires_holding: operator` and rank 0. On a tenant without the holding the other wins; on the platform the rank-0 home wins. Equal ranks break by slug.
- [ ] **Step 1b: Step metadata from YAML.** Importing a YAML step with `metadata` dies today (`WorkflowStep->create` passes the hash to `insert`: "Cannot bind a reference"), and Tasks 4.3 and 5.6 put metadata in YAML. Failing test in `t/dao/workflows.t`: `from_yaml` with step metadata stores it as `jsonb` and `to_yaml` emits it back (`t/workflow/yaml-serialization.t` round trip). Implement it in `WorkflowStep->create`.
- [ ] **Step 2: Implement.** `homes_for_role` is a DAO method, so its `jsonb` query stays in `lib/Registry/DAO`. A home's menu is read from its first step's metadata whatever its class, so `admin-dashboard` (`AdminDashboardOverview`) and the storefront (`ProgramListing`) keep their classes. `Home` is the class for a home with none of its own: its `landing_data` hands the template its menu and processes no input. A home's URL is `/<slug>`, except the storefront's, which is `/`; `home_url` knows this.
- [ ] **Step 3: Run.** Expected: PASS.

### Task 4.2: Validated menu metadata and the operator CLI

**Files:** `lib/Registry/DAO/Workflow.pm` (`set_home`), `lib/Registry/Command/home.pm` (beside `workflow.pm` and `tenant.pm`), `t/dao/home-metadata.t`, `t/unit/home-command.t`

- [ ] **Step 1: Failing test.** `set_home($db, $slug, { home_for, home_rank, menu })` refuses unknown roles, menu entries naming a slug the schema lacks, and non-text labels; it accepts a valid menu and writes it to the first step's metadata. `registry home show <tenant> <slug>` prints it; `registry home set <tenant> <slug> <file.json>` writes it through `set_home`. Like the existing commands (`workflow`, `tenant`, `template`), it checks no authority itself: shell access to the deployment is the operator's authority.
- [ ] **Step 2: Implement.** Tenants have no editor (ADR 008 decision 1); this is the operator's tool.
- [ ] **Step 3: Run.** Expected: PASS.

### Task 4.3: The default homes

**Files:** `workflows/platform-dashboard.yml` and its `index` template, `workflows/admin-dashboard.yml`, `workflows/tenant-storefront.yaml`, their templates, `templates/home/_menu.html.ep`, a data migration, `lib/Registry.pm` (redirects for `/teacher/`, `/parent/dashboard`, `/waitlist/status`), `t/controller/default-homes.t`

The tenant homes are workflows every Solo holder already has, so they reach tenants by data migration alone.

- [ ] **Step 1: `platform-dashboard`** (`home_for: [admin]`, `home_rank: 0`, `requires_holding: operator`), new, with a menu of the `platform-*` slugs. Its template embeds the platform panels and links to `/platform/jobs`. The platform holds it at import.
- [ ] **Step 2: `admin-dashboard` is the admin and staff home.** A data migration sets its first step's metadata (`home_for: [admin, staff]`, `home_rank: 10`, the menu) in `registry` and every tenant schema, skipping copies whose metadata differs from today's. Its template shows each panel only when the viewer's role admits the panel's route (the Task 2.1 predicates), and gains: today's events with links to `/teacher/attendance/:event_id`; a messages panel (unread count, recent, a link to `/messages`); and, for admins only, a Settings panel linking `/admin/domains`, `/admin/connections` and `/admin/brand`. `/teacher/` and `/teacher/dashboard` redirect to `/admin-dashboard`.
- [ ] **Step 3: The storefront is the family home.** The same migration sets `tenant-storefront`'s first step's metadata (`home_for: [parent, student]`, `home_rank: 10`, the family menu: bookings-related workflows the family may start, e.g. `session-checkout`, `in-studio-booking`, `entitlement-refund`, `entitlement-change`). Signed out, `/` renders as today. Signed in as a parent, it adds the family panels above the listing, each embedded with `hx-get`: **bookings**, a new fragment route `/parent/dashboard/bookings` (`parent_dashboard#bookings`) carrying what only `parent_dashboard#index` renders today (bookings per child, "Pay now" from the async pay-link read, Transfer and Drop per booking, waitlist offers); the existing `upcoming_events` and `recent_attendance` fragments; waitlist status from `/waitlist/status`, which stays a route and returns a fragment for `HX-Request` (Task 2.5); and a messages panel linking `/messages`. Only `/parent/dashboard` redirects to `/`. A tenant whose storefront is another workflow (`storefront_workflow`) gets the metadata by operator CLI (Task 4.2), not by migration.
- [ ] **Step 4:** Its verify checks the metadata in each unskipped schema. Update both YAML files too, so a fresh database matches. Every home's template uses the shared `home/_menu` partial.
- [ ] **Step 5: Failing test.** On a tenant that holds Solo (no new version), and on the platform:
  - each default home renders, for its own roles only, each menu entry `may_start_workflow` admits, and no other;
  - each entry is a link whose GET answers below 400;
  - each embedded panel answers 200 as a fragment;
  - an operator-edited menu survives a re-run of the default-menu migration;
  - staff see no admin-only panel, and an anonymous visitor to `/` sees no family panel;
  - each redirect lands where Step 2 and Step 3 say;
  - each Settings and messages panel link answers below 400 for the roles that see it, and staff see no Settings panel.
- [ ] **Step 6: Run.** Expected: PASS.

### Task 4.4: Sign-in lands on the home; a finished task returns home

**Files:** `lib/Registry/Controller/Auth.pm` (`%HOME`, `_home`), `lib/Registry/Controller/Workflows.pm` (the three `render(text => 'DONE', status => 201)` sites), `t/lib/Test/Registry/Helpers.pm` (`submit_form`), `t/controller/sign-in-lands-on-home.t`, `t/controller/finished-run-goes-home.t`

- [ ] **Step 1: Failing tests.**
  - Each persona signs in and lands on their resolved home's URL. A person with no home lands on `/`.
  - The operator gives one tenant's `in-studio-day-view` `home_for: [staff]` with a lower rank (Task 4.2); that tenant's staff land there and its admins still land on `admin-dashboard`. Configuration decides; no code changes.
  - A run that completes with a continuation still redirects to its parent. A run that completes with none redirects (302) to the person's home, or `/` with no home or no person.
- [ ] **Step 2: Implement.** `_home` resolves through `home_for`; delete `%HOME`. Replace each `DONE`/201 response with the redirect.
- [ ] **Step 3: `submit_form`** expects 302 or 201 today. Remove the 201 branch once no path returns it, and fix each test that asserted 201 to assert the redirect to home. Their intent stays.
- [ ] **Step 4: Run** the tests, `t/controller/`, `t/integration/`, `t/user-journeys/` and the wide run. Expected: PASS. Commit, push. PR 4 is done when perigrin merges it.

---

## PR 5: The shell

### Task 5.0: Edited tenant copies, before anything is removed

- [ ] **Step 1: A pre-check migration**, `shell-precheck`. It loops over `registry` and every tenant schema with `templates`, and `RAISE`s, stopping the deploy, listing each edited row that differs from the registry original and either names `layout 'dashboard'`, `layout 'default'` or `layout 'teacher'`, or uses a class from `app.css` section 13. With no such rows it changes nothing.
- [ ] **Step 2:** Run it against a copy of production's template rows, obtained through perigrin. If it raises, stop and report. Nothing in Task 5.5 Steps 5-6 runs until it is clean.

### Task 5.1: The shell's CSS

**Files:** `public/css/app.css` (new section "18. PAGE SHELL"), `docs/design-system.md` ("Page shell")

- [ ] **Step 1: Base-first CSS**, with `min-width` layers at 768px and 1280px only, and tokens only.
  - Classes: `.shell`, `.shell-bar`, `.shell-brand`, `.shell-menu-button`, `.shell-sheet`, `.shell-group`, `.shell-link`, `.shell-main`, `.shell-footer`.
  - The bar is at most 56px under 768px and is sticky; the sheet is a `<dialog>`.
  - Touch targets are at least 44px.
- [ ] **Step 2:** Add an overflow-wrap class for the long URL on the connected-apps page (173px overflow at 375px in the audit). Lay out radio and checkbox labels inline in workflow fieldsets.
- [ ] **Step 3:** Document the shell: anatomy, breakpoints, the brand tokens, and the rule that the menu comes from the viewer's home.

### Task 5.2: `layouts/app`, the menu partial, the sheet

**Files:** `templates/layouts/app.html.ep`, `templates/layouts/_menu.html.ep`, `public/js/components/nav-sheet.js`

- [ ] **Step 1:** `app` merges the four layouts' heads: theme script, CSS, CSRF meta and injector, HTMX config, `content 'head'` and `'javascript'`, `data-layout`, and `enable_background_effects` / `no_container`.
- [ ] **Step 2: The bar.** The brand links to the viewer's home, or to `/` when signed out. Signed in, it shows the Menu button; signed out, "Sign in". "Powered by Registry" in the footer on tenant hosts.
- [ ] **Step 3: The menu partial** renders the viewer's home menu (`home_for`), each entry a plain link to `/<slug>`, shown only if `may_start_workflow` admits the viewer. The current entry gets `aria-current="page"`. From 768px the groups render as dropdowns.
- [ ] **Step 4:** `nav-sheet.js` opens the dialog with `showModal()`, sets `aria-expanded`, closes on Escape, backdrop click and entry click, and returns focus. With no JS the menu renders inline.

### Task 5.3: The 403 page

**Files:** `templates/errors/forbidden.html.ep`, `lib/Registry.pm` (the guard wrappers and `require_*`), `t/controller/forbidden-page.t`

- [ ] **Step 1: Failing test.** Staff `GET /offer-publishing` answers 403 with the shell, a heading saying what was refused, and a link to their home. JSON and `X-Requested-With` requests get `{"error":"Forbidden"}`. Anonymous requests are redirected to sign-in, as today. A Task 2.4 refusal renders the same page.
- [ ] **Step 2: Implement**, and update `t/priceops/day-one.t`'s `content_is('Forbidden')` assertions to the page.

### Task 5.4: The workflow layout extends the shell

**Files:** `templates/layouts/workflow.html.ep`, `t/controller/workflow-layout.t`

- [ ] **Step 1:** `% extends 'layouts/app'`. Keep the header, the progress component, the `navigation` block and `data-layout="workflow"`.
- [ ] **Step 2:** `t/controller/workflow-layout.t` asserts `body[data-layout="workflow"]`, `main[data-component="workflow-container"]`, the `workflow-progress.js` tag and the title. Keep the first three. The title becomes the platform's display name. Add assertions for the bar.

### Task 5.5: Move every template onto the shell

**Files:** the templates found by `grep -rlE "(layout|extends) '?(layouts/)?(dashboard|default|workflow|teacher)" templates`, `t/unit/no-utility-classes.t`

- [ ] **Step 1: Test first.** `t/unit/no-utility-classes.t` holds `@MOVED` and fails if a moved template uses a class defined in `app.css` section 13. It parses that section's selectors from its heading to section 14's. `.hidden` is section 14 (a state class scripts toggle) and is not flagged. The test also fails if a moved template names a layout other than `app` or `workflow`.
- [ ] **Step 2: Move the templates in batches, one commit each:** the landing pages from PR 3 and the homes from PR 4; `admin/*`; `admin-dashboard/*`; `teacher/*`; `parent_dashboard/*`; `messages/*`; `waitlist/*`; `auth/*`; `oauth/*`; `platform/*` (drop `platform/_nav`; `t/security/platform-nav.t` now asserts the shell on every platform page); `locations`, `terms`, `not_found`, `exception*`, `workflow-not-included`; the storefronts and `index`; the workflow step templates (helper classes only). For each batch: switch the layout, swap the helper classes, add the files to `@MOVED`, and run their controller tests.
- [ ] **Step 3:** The storefronts and the landing page keep `no_container` and background effects.
- [ ] **Step 4: Update the tests pinned to what is removed**, before removing it: `t/css/structure.t`, `t/frontend/js-fixes.t`, `t/css/layout-fixes.t`, `t/css/style.t`, `t/css/classless.t`, `t/controller/staff-account-creation.t`, `t/user-journeys/jordan/01-admin-dashboard.t`, `t/user-journeys/amara/01-attendance.t`, `t/controller/platform-usage.t`, `t/security/platform-cli-has-admin-screen.t`, `t/controller/dashboard-navigation.t`, and PR 2's `guard-predicates.t` HTML shape. Find the rest with `grep -rln "dashboard-nav\|workflow-nav\|workflow-logo\|teacher-\|platform/_nav\|layouts/\(dashboard\|default\|teacher\)" t`. Each keeps its intent against the shell.
- [ ] **Step 5:** After Task 5.0 is clean, remove `layouts/dashboard`, `layouts/default`, `layouts/teacher` and their `app.css` rules. Layouts are never copied to tenants, so no tenant rows need deleting; confirm with a query in the PR description.
- [ ] **Step 6:** Before deleting section 13, check `grep -rn "classList\|className" public/js templates` for any section-13 class a script toggles, and move it to section 14 if found. Then delete section 13, and make `@MOVED` every template.

### Task 5.6: Background workflows answer 404 in a browser

**Files:** `workflows/attendance-check.yml`, `workflows/entitlement-stripe-move.yml`, `lib/Registry/Controller/Workflows.pm`, `t/controller/background-workflow-404.t`

- [ ] **Step 1: Failing test.** As admin, `GET /attendance-check` answers 404 (500 today), and so does `/entitlement-stripe-move`.
- [ ] **Step 2: Implement.** Mark both as background: `workflows` has no metadata column, so put `background: true` in the first step's `metadata`, in the YAML and by data migration for existing rows in every schema. `/:workflow` GET answers 404 for such a workflow. Its job keeps starting it, since jobs do not come through the route.

### Task 5.7: Shell tests

**Files:** `t/controller/dashboard-navigation.t` (rewrite), `t/playwright/shell.spec.js`

- [ ] **Step 1:** Rewrite `t/controller/dashboard-navigation.t`. For each persona, the rendered menu equals the home's metadata menu filtered by `may_start_workflow`, read from the database, with no literal link list.
- [ ] **Step 2:** `shell.spec.js` runs on a tenant host signed up through the funnel, for admin, staff and parent at 375×812, and for the platform admin on the platform host. It checks: the bar is at most 56px; the Menu opens and closes with focus handled; every menu link answers below 400; the display name shows; overflow is zero at 375, 768, 1280 and 1920; `captureScreens` runs at each step.
- [ ] **Step 3:** Update the specs that select old nav markup (`grep -rln "dashboard-nav\|workflow-logo" t/playwright`) to select by role and name after opening the Menu.
- [ ] **Step 4: Run** the wide run and the full Playwright suite. Expected: all pass. Commit, push. PR 5 is done when perigrin merges it.

---

## PR 6: Students

### Task 6.1: Remove the phantom `instructor` role

- [ ] `grep -rn instructor lib templates t`. Remove it from each role regex, in `Controller/Messages.pm`, `templates/messages/show.html.ep` and `started_by`. Run the Messages tests and `t/security/`.

### Task 6.2: Students on the family home

A student's own bookings are entitlements with `holder_user_id` equal to the student's user id. There is no `enrollments` table. No user account is linked to a family member, so a booking a parent made for a child stays the parent's.

- [ ] **Step 1: Failing test** `t/controller/student-home.t`, on a tenant host. Seed a parent with a child, the child's booking and a pay link, and a student holding one entitlement of their own.
  - The student lands on the family home (`/`, the storefront signed in), and its bookings panel (`/parent/dashboard/bookings`, Task 4.3) shows exactly their booking.
  - Neither that student nor a second student sees the child's booking or the parent's pay link.
  - The student reads only messages whose recipient is their user id. Add the student case in `lib/Registry/DAO/Message.pm`, which fetches with `recipient_type = 'parent'` today.
- [ ] **Step 2: Implement.**
  - Add `student` to the family guards (Task 2.1) and to the `/parent/dashboard/*` fragment routes' guards; the storefront's `home_for` already names `student` (Task 4.3 Step 3).
  - Scope the bookings fragment's DAO calls (`Family->dashboard` and the pay-link read) by holder for students.
  - Composing messages stays staff-only.
- [ ] **Step 3:** Add the student to `shell.spec.js` and to the persona tests. Run the wide run. Commit, push. PR 6 is done when perigrin merges it.

---

## PR 7: Coverage and journeys

### Task 7.1: Coverage by tags, proven at run time

- [ ] **Step 1: In `t/playwright/fixtures/base.js`.** A test declares coverage with Playwright tags, `@journey:<workflow-slug>` and `@route:<route-name>`. The fixture records every main-frame navigation, and after the test fails it unless each tag was visited: a `@journey` tag counts when a recorded path is `/<slug>` or one of its steps; a `@route` tag counts when a recorded path matches the route's pattern, with each `:placeholder` matching one segment.
- [ ] **Step 2:** `t/security/every-route-has-a-journey.t` collects every workflow slug and every GET route. It excludes fragment routes, `/.well-known/*`, `/mcp`, `/brand/logo/*` and redirect-only routes (PR 3's old routes). Each remaining item needs a tag in some spec, or an entry in `t/playwright/journey-exclusions.json` with a reason. A tag or exclusion naming nothing also fails. Bracket it: removing one tag in a scratch copy turns it red.
- [ ] **Step 3: Seed the exclusions:** `attendance-check` and `entitlement-stripe-move` (background); `registry-storefront` (served at `/` on the platform host); the four older program-* workflows (to be retired; no journeys).
- [ ] **Step 4:** Tag the existing specs with what they drive. What the test still reports is the gap list, computed rather than typed.

### Task 7.2: Journeys on tenant hosts

- [ ] **Step 1: Shared helpers in `journey_helpers.js`.** Extract `signUpTenant(page, testDB, state)` from `morgan.spec.js`, and make `morgan.spec.js` use it. Add `seedFamily(testDB, slug)`: a parent with a child, and a student, each added to the tenant with their role.
- [ ] **Step 2: One journey per gap.** Each starts from the persona's home menu at 375px, carries its tag, asserts its result in the database, and calls `captureScreens` at each step.
- [ ] **Step 3: The fixture checks every journey's menu.** After each signed-in test, it opens the Menu and requests each link's target as that persona. It fails on any status of 400 or above.
- [ ] **Step 4: The fixture checks the host.** It fails a test that signs in on the platform host (`127.0.0.1:3001`) unless the spec is listed in `t/playwright/platform-journeys.json` with a reason saying the journey is about the platform. The specs to move are exactly those it fails on its first run. List them in the PR description, then move each to a tenant host with `signUpTenant`, seeding the tenant's schema.
- [ ] **Step 5: Run** the full Playwright suite and the wide run. Expected: all pass, with only the seeded exclusions and any perigrin approves.
- [ ] **Step 6: Re-run the audit.** Use `UI_SCREENSHOTS=<dir>`, then `node t/playwright/screens-report.js <dir>`. Expect zero overflow, and a bar of at most 56px at phone width, on every screen. Publish the contact sheet to perigrin. Commit, push. PR 7 is done when perigrin merges it.

---

## Out of scope

- A tenant-facing editor for homes and menus; the operator configures them (Task 4.2).
- A panel catalogue for dashboards.
- Retiring the older program-* workflows (separate issue).
- pvm bugs #785, #786 and #787.
- Any theme beyond name, logo and accent.
