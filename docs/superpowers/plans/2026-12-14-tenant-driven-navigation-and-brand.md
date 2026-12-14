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
- **Templates are also stored in the database.** `Mojolicious::Plugin::DBTemplates` serves a template from the request tenant's schema when the registry index knows its name, and that copy shadows the file. Every PR that edits a template runs `carton exec ./registry template import registry` in its test setup, which `Test::Registry::DB` already does through the schema dump. Task 3.8 checks how tenant copies are refreshed before any layout is deleted.
- **Environment.** `PATH` comes from `pvm init` (the session's `.bashrc`), then:
  `EMAIL_SENDER_TRANSPORT=Test LANG=C.UTF-8 STRIPE_SECRET_KEY=ci_placeholder_not_a_stripe_key`.
  Add `PATH=/usr/lib/postgresql/16/bin:$PATH` where `initdb` is not on `PATH`. Never use a live Stripe key. `t/service/stripe-async-bug.t` needs live Stripe and fails in a sandbox; that is expected and is the only allowed failure.
- **Single test:** `carton exec prove -lv t/path/file.t`. **Wide run:** `carton exec prove -lr -j4 t/dao t/controller t/security t/unit t/database t/integration t/user-journeys t/e2e`.
- **Playwright:** `npx playwright test <spec> --project=chromium --trace off`. Set `PW_CHROMIUM_PATH=/opt/pw-browsers/chromium` in the cloud sandbox.
- **Commits.** End every commit message with the session's attribution lines. Push the branch; open a PR only when perigrin asks.

## Declared Deviations From The Spec

1. **The brand lives in its own table, `registry.tenant_brands`, not in new columns on `registry.tenants`.** `Registry::DAO::Object::find` selects `*` and passes every column to `new` (`lib/Registry/DAO/Object.pm:16-17`). Object::Pad refuses named parameters a class does not declare. A column added to `registry.tenants` would therefore break every `Tenant->find` in the release still serving while the migration deploys. That breaks the expand-then-contract promise. Every tenant listing (the fleet screen, the reconcilers) would also carry logo bytes. A one-row-per-tenant table avoids both, and `Tenant->brand` reads it. The spec's fields, CHECKs and fallbacks are unchanged.
2. **`requires_holding` is checked at the run gate as well as by the nav.** The spec puts it on the nav. Task 2.4 also refuses a run in `require_workflow_role`, because a link the nav hides but the URL still opens is the audit's finding, not its fix.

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
-- ABOUTME: Its own table so registry.tenants rows (read with SELECT *) are unchanged for the release serving.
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
    updated_by   uuid REFERENCES registry.users (id),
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
  - **Contrast:** `ratio('#ffffff', '#000000') == 21`. `ratio('#bf349a', '#ffffff')`, the default `--color-primary`, is ≥ 4.5. A pale accent such as `#f7e8f2` against white is < 4.5. Use the WCAG relative-luminance formula, the same maths as `contrastFailures` in `t/playwright/fixtures/ui-checks.js`.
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
  - `set_brand($db, { accent_color => '#f7e8f2' }, $user_id)` dies, and the message names the contrast ratio.
  - `set_brand` with a valid accent stores it, and `brand` returns it.
  - `set_brand` with an SVG logo stores the cleaned bytes and a `logo_sha256` of the stored bytes. `brand->{logo_url}` is `/brand/logo/<sha>`.
  - `set_brand($db, { logo => undef })` clears all three logo columns.
  - Each field falls back on its own: display name set, accent unset.
- [ ] **Step 2: Implement** `TenantBrand` as a `Registry::DAO::Object` with `table 'registry.tenant_brands'`. `set` upserts with `INSERT ... ON CONFLICT (tenant_id) DO UPDATE`, inside the DAO.
  - The accent is checked against both card backgrounds with `Registry::Brand::Contrast`. Take the light and dark `--card-bg` values from `public/css/theme.css`: `rgba(255,255,255,0.85)` over the light page background, and `rgba(26,8,41,0.85)` over the dark one. Composite each onto its page background first.
  - PNG and WebP are checked by magic bytes and size. SVG goes through `Registry::Brand::Svg`.
- [ ] **Step 3:** `Tenant->brand($db)` and `Tenant->set_brand($db, $fields, $user_id)` delegate to `TenantBrand`. `brand` never selects the `logo` column; `logo_bytes($db, $sha)` does, for the logo route only.
- [ ] **Step 4: Run** `carton exec prove -lv t/dao/tenant-brand.t t/unit/no-sql-outside-dao.t`. Expected: PASS.

### Task 1.4: The `brand` helper and the logo route

**Files:** `lib/Registry.pm`, `lib/Registry/Controller/Brand.pm`, `t/controller/brand-logo.t`

- [ ] **Step 1: Failing test**, on a tenant host (`local $ENV{REGISTRY_BASE_DOMAINS} = 'localhost'`, `Host: <slug>.localhost`, as `t/controller/admin-connections.t:14,22` does):
  - `GET /brand/logo/<sha>` returns 200 with the stored type and `Cache-Control: public, max-age=31536000, immutable`. For SVG the response also sends `Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'`.
  - A stale sha gets a 302 to the current one.
  - A tenant with no logo gets 404.
  - Another tenant's sha on this host gets 404; it is never served cross-tenant.
- [ ] **Step 2: Helper.** `$c->brand` resolves `Tenant` for `$c->tenant` once per request and caches it in the stash. On the platform host it resolves to the platform tenant through `Tenant->platform`; there is no special case. The route is public (anonymous storefront visitors need the logo).
- [ ] **Step 3: Run the test.** Expected: PASS.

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
- [ ] **Step 2: Implement.** Replace every literal `TINY ART EMPIRE` / `Tiny Art Empire` with `brand->{display_name}`. When `logo_url` is set, render `<img src alt>` with the display name as `alt`. Emit the accent override in the head as one `<style>` setting `--color-primary`, `--color-primary-hover`, `--color-primary-dark` and `--color-primary-light` for `:root` and the dark-scheme selectors `theme.css` uses. Derive the variants with `color-mix()` in CSS, not in Perl, so the shell stays token-driven.
- [ ] **Step 3: Platform marketing copy.** `index.html.ep` and `registry-storefront/landing.html.ep` keep their sentences, with the platform's display name in place of the literal. Set the platform tenant's brand row (display name "Tiny Art Empire") in a data step of the migration, or through `registry platform` bootstrap config: check `Tenant->bootstrap_platform` and use whichever path already seeds platform data. The page reads the same afterwards; the name is now data.
- [ ] **Step 4: Fix the tests that assert the literal.** Run `grep -rln -i "tiny art empire" t`. Today that finds `t/controller/dashboard-navigation.t`, `t/controller/registry-landing-page.t`, `t/controller/workflow-layout.t`, `t/user-journeys/jordan/01-admin-dashboard.t`, `t/user-journeys/amara/01-attendance.t` and the Playwright specs listed by `grep -rln -i "tiny art empire\|studio is live" t/playwright`. Each assertion changes to the fixture tenant's display name. None is deleted.
- [ ] **Step 5: "studio" copy.** Run `grep -rn -i "studio" templates | grep -v -i "in-studio"`. Change every user-facing use that means the customer organisation to "tenant" or the display name. That includes `#create-studio` and "your studio is live" in `templates/tenant-signup/*`. Update the specs that match those strings (`morgan.spec.js`, `lifecycle.spec.js`, `tenant-team.spec.js`, `tenant-signup.spec.js`). Keep element ids stable where a spec selects on them; rename the id and the selector together if you do change it.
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
- [ ] **Step 3: Run the test**, plus `t/security/` (the role tests guard these paths). Expected: PASS.

### Task 2.2: `requires_holding` on workflows

**Files:** `sql/deploy/workflow-requires-holding.sql` (+ revert, verify), `lib/Registry/DAO/Workflow.pm`, `workflows/platform-fee-refund-exception.yml`, `t/dao/workflow-requires-holding.t`

- [ ] **Step 1: Migration.** Follow `sql/deploy/workflow-roles-data.sql`: loop over `registry` plus every tenant slug whose `workflows` table exists, and run `ALTER TABLE %I.workflows ADD COLUMN IF NOT EXISTS requires_holding text`. The column is nullable with no default. Verify checks that the column exists in `registry.workflows` and in every tenant schema that has `workflows`. Regenerate the test dump.
- [ ] **Step 2: Failing test.** `from_yaml` accepts `requires_holding: operator` and stores it. It refuses any value that is not a resource name `Tenant->holds` can answer; take the known set from `registry.resources`, through a DAO method. The field round-trips through `find`.
- [ ] **Step 3: Implement.** Add `field $requires_holding :param :reader = undef;` to `Workflow`, and parse it in `from_yaml` next to `roles` and `public` (`lib/Registry/DAO/Workflow.pm:248-263`).
- [ ] **Step 4:** Add `requires_holding: operator` to `workflows/platform-fee-refund-exception.yml`. Run `carton exec ./registry workflow import registry` in the test setup, as the existing workflow tests do.
- [ ] **Step 5: Run the test** and `t/security/workflow-roles-cover-every-workflow.t`. Expected: PASS.

### Task 2.3: The run gate honours `requires_holding`

**Files:** `lib/Registry.pm` (`require_workflow_role`), `t/security/operator-workflows-need-the-holding.t`

- [ ] **Step 1: Failing test.** On a tenant host, a tenant admin GETs `/platform-fee-refund-exception` and gets 403; today it gets 200, per the audit. The platform admin on the platform host gets 200.
- [ ] **Step 2: Implement.** After the role check in `require_workflow_role`, if `$workflow->requires_holding` is set, refuse unless `Tenant->holds($db, <this tenant's id>, $holding)`. Use the same 403 rendering as the rest of the gate.
- [ ] **Step 3: Run the test.** Expected: PASS.

### Task 2.4: `Registry::Navigation`

**Files:** `lib/Registry/Navigation.pm`, `t/unit/navigation-items.t`, `t/controller/navigation-for-persona.t`

- [ ] **Step 1: Define the item list.** It is data, not code; groups are in display order.

```perl
# ABOUTME: Every nav item the app can show, and the rule for whether this request may see it.
# ABOUTME: Visibility asks the same predicates the routes' guards use, so a shown link cannot refuse.
use 5.42.0;
use Object::Pad;

class Registry::Navigation {
    # group, label, and either workflow => slug or route => name (+ guard).
    # The guard on a route item is the predicate its route's `under` uses.
    our @ITEMS = (
        [ Platform => 'Tenants',    route => 'platform_tenants',  guard => 'is_platform_admin' ],
        [ Platform => 'Revenue',    route => 'platform_revenue',  guard => 'is_operator' ],
        [ Platform => 'Usage',      route => 'platform_usage',    guard => 'is_operator' ],
        [ Platform => 'Runbook',    route => 'platform_runbook',  guard => 'is_platform_admin' ],
        [ Platform => 'Settings',   route => 'platform_settings', guard => 'is_platform_admin' ],
        [ Platform => 'Jobs',       path  => '/platform/jobs',    guard => 'is_operator' ],
        [ Platform => 'Return a platform fee', workflow => 'platform-fee-refund-exception' ],
        [ Today    => 'Dashboard',  route => 'admin_dashboard',   guard => [ has_role => qw(admin staff) ] ],
        [ Today    => 'Day view',   workflow => 'in-studio-day-view' ],
        [ Today    => 'Attendance', route => 'teacher_dashboard', guard => [ has_role => qw(admin staff) ] ],
        [ Today    => 'Make-up bookings', workflow => 'makeup-booking' ],
        [ Today    => 'Requests',   workflow => 'entitlement-decision' ],
        [ Programs => 'Sessions',   workflow => 'session-setup' ],
        [ Programs => 'Classes',    workflow => 'in-studio-class-setup' ],
        [ Programs => 'Schedule',   workflow => 'in-studio-schedule' ],
        [ Programs => 'Offers',     workflow => 'offer-publishing' ],
        [ Programs => 'Locations',  workflow => 'location-management' ],
        [ People   => 'People',     route => 'admin_people',      guard => [ has_role => qw(admin staff) ] ],
        [ People   => 'Add a user', workflow => 'user-creation' ],
        [ People   => 'Messages',   route => 'messages_index',    guard => [ has_role => qw(admin staff parent student) ] ],
        [ Money    => 'Payments',   route => 'admin_billing',     guard => [ has_role => 'admin' ] ],
        [ Settings => 'Brand',      route => 'admin_brand',       # named in Task 1.5
              guard => [ has_role => 'admin' ] ],
        [ Settings => 'Domains',    route => 'admin_domains',     guard => [ has_role => 'admin' ] ],
        [ Settings => 'Templates',  route => 'admin_templates',   guard => [ has_role => 'admin' ] ],
        [ Settings => 'Connected apps', route => 'admin_connections', guard => [ has_role => qw(admin staff) ] ],
        [ Family   => 'Home',       route => 'parent_dashboard',  guard => [ has_role => qw(parent student) ] ],
        [ Family   => 'Book',       path  => '/',                 guard => [ has_role => qw(parent student) ] ],
        [ Family   => 'Waitlist',   route => 'waitlist_status',   guard => [ has_role => qw(parent student) ] ],
    );
    ...
}
```

  - **Parents and students.** `Family` replaces `People` for them: their Messages link appears in `Family`, not `People`. Express this with the guard, not by duplicating items. Builder's choice of mechanism.
  - **Older program-* flows.** `program-creation`, `program-type-management`, `program-location-assignment` and `program-setup` are deliberately absent (spec decision).
  - **Teaching staff.** For staff who teach, `Today` sorts first. Ask `Registry::DAO::Event` (add `teaches_soon($db, $user_id, 14)` if no such method exists) whether the user is `teacher_id` of an event in the next 14 days. Ordering only; it grants nothing.

- [ ] **Step 2: Visibility rule**, in `for($c)`:
  - **Route item:** the route exists, and its guard predicate is true.
  - **Workflow item:** `$c->dao->find('Registry::DAO::Workflow', { slug })` exists and is not disabled. Its `roles` contain `$c->tenant_role`, or it is `public`. `Workflow->can_run($db, $workflow, <runner>)` is true, with the same runner `require_workflow_role` passes. If `requires_holding` is set, `Tenant->holds` is also true.
  - Cache the result in the stash for the request. Empty groups are dropped.
- [ ] **Step 3: Unit test** `t/unit/navigation-items.t`:
  - every `route =>` names a route that exists in the app (`$app->routes->find`);
  - every `workflow =>` has a YAML file in `workflows/`;
  - every route item's `guard` matches the guard its route's `under` actually calls. Walk the route tree as `t/security/platform-nav.t` does, and map each `under` callback to its predicate with a small table in the test. A new item with the wrong guard therefore fails.
- [ ] **Step 4: Persona test** `t/controller/navigation-for-persona.t`. Build:
  - a tenant that accepted Solo, the same as `t/playwright/setup_payment_test_data.pl` (`accept_solo`);
  - an admin, a staff member, a parent and a student, each through `Tenant->add_user` with the role;
  - the platform admin.

  For each persona, assert that the exact list of labels `for($c)` returns matches the spec's table. Then **request every returned href as that persona and assert the status is not 403 and not 5xx.** That is the property the audit crawl measured, now enforced.
- [ ] **Step 5: Run the tests** and `t/unit/no-sql-outside-dao.t`. Expected: PASS.

### Task 2.5: File the program-* removal issue

- [ ] Create a GitHub issue on `tamarou/registry`: "Retire program-creation, program-type-management, program-location-assignment and program-setup". Link the spec's decision table. List the templates, steps, YAML and tests involved (`grep -rln "program-creation\|program-type-management\|program-location-assignment\|program-setup" lib templates workflows t`). It follows the `retire-stale-workflows` pattern (a new Solo version without their run rights). Do not implement it here.
- [ ] **Commit and push.** PR 2 is done when perigrin merges it.

---

## PR 3: One shell, mobile first

Branch from `main` after PR 2 merges. This PR is the largest. Commit it task by task, so review can follow each move.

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
- [ ] **Step 3: Update** `t/controller/workflow-layout.t`, which asserts the old `workflow-logo`. Assert the shell bar and back link instead.

### Task 3.5: Move every template onto the shell

**Files:** every template with `layout 'dashboard'`, `layout 'default'`, `layout 'workflow'` or `extends 'layouts/workflow'` (135 files today: `grep -rlE "(layout|extends) '?(layouts/)?(dashboard|default|workflow)" templates`); `templates/platform/*.html.ep`; `t/unit/no-utility-classes.t`

- [ ] **Step 1: Write `t/unit/no-utility-classes.t` first.**
  - It holds `@MOVED`: templates on the shell.
  - It fails if any of them contains a class token from the helper set defined in `app.css` (`text-sm`, `text-xs`, `text-lg`, `text-xl`, `text-2xl`, `text-center`, `mb-*`, `mt-*`, `ml-*`, `p-*`, `hidden`, `grid-auto`). Take the set by parsing `public/css/app.css` for the utility section (`grep -n "^\.\(p\|m[tblrxy]\?\|text\)-" public/css/app.css`), not from a list typed here.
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
- [ ] **Step 4: Remove the old layouts:** `layouts/dashboard`, `layouts/default`, `layouts/teacher`. `grep -rn "layout 'dashboard'\|layout 'default'\|layout 'teacher'\|layouts/default" templates lib` must return nothing. Delete the `.dashboard-nav*`, `.workflow-nav` and `.teacher-*` rules from `app.css`.
- [ ] **Step 5: Delete the helper-class definitions** from `app.css` once `t/unit/no-utility-classes.t` covers every template. Make `@MOVED` "all templates" by globbing.

### Task 3.6: Background workflows answer 404 in a browser

**Files:** `lib/Registry.pm` or `lib/Registry/Controller/Workflows.pm`, `t/controller/background-workflow-404.t`

- [ ] **Step 1: Failing test.** As admin, `GET /attendance-check` returns 404 (it returns 500 today), and so does `GET /entitlement-stripe-move`.
- [ ] **Step 2: Implement.** Find how a workflow is marked as run by a job. Check `Registry::Job::AttendanceCheck` and the two YAMLs for a field such as `background` or `trigger`. If no field exists, add `background: true` to both YAMLs and to `from_yaml`. That needs no column, if the import already stores unknown keys in the workflow's metadata JSON; check, and if not, use a nullable column with the same pattern as Task 2.2. The `/:workflow` GET answers 404 for a background workflow.

### Task 3.7: Nav and shell tests replace the old ones

**Files:** `t/controller/dashboard-navigation.t` (rewrite), `t/playwright/shell.spec.js` (new)

- [ ] **Step 1:** Rewrite `t/controller/dashboard-navigation.t` to assert the shell's nav for each persona, against `Registry::Navigation`, with no literal link lists.
- [ ] **Step 2:** New `t/playwright/shell.spec.js`, on a tenant host signed up through the funnel (as `morgan.spec.js` does). For admin, staff and parent at 375×812:
  - the bar is no taller than 64px;
  - the Menu button opens the sheet, Escape closes it, and focus returns to the button;
  - every nav link answers below 400;
  - the display name is visible;
  - horizontal overflow is 0 at 375, 768, 1280 and 1920 (use `horizontalOverflow` from `fixtures/ui-checks.js`);
  - `captureScreens` runs at each step.
- [ ] **Step 3: Update** every Playwright spec that selected `.dashboard-nav`, `.workflow-logo` or a literal nav link: `grep -rln "dashboard-nav\|workflow-logo\|dashboard-nav-link" t/playwright`. Select by role and name instead (`getByRole('link', { name: 'People' })`), after opening the menu at phone size.

### Task 3.8: Tenant copies of templates

- [ ] **Step 1:** Read `lib/Registry/Command/template.pm` and `Mojolicious::Plugin::DBTemplates` to establish whether `template import registry` refreshes tenant schemas' rows, and whether any tenant row for a layout can differ from registry's (TemplateEditor edits).
- [ ] **Step 2:** Removed layouts must not survive as tenant rows that still render. Add a data migration that deletes the `layouts/dashboard`, `layouts/default` and `layouts/teacher` rows from registry and every tenant schema, following `sql/deploy/retire-stale-workflows.sql`'s loop. Its verify checks that no such rows remain. If a tenant has customised one of those layouts, stop and ask perigrin before deleting it.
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

- [ ] **Step 1: Failing test.** A student on a tenant host gets 200 from `/parent/dashboard`, showing only bookings where the student is the family member booked. A student gets 200 on `/messages` and sees only messages addressed to them. A student's nav is Home, Book, Messages, Waitlist.
- [ ] **Step 2: Implement.**
  - Add `student` to the `/parent` `require_role`.
  - In the dashboard DAO calls, scope by the signed-in user: as a family (parent), or as the booked family member (student). Read how bookings reference a student, and use the existing family-member link; add no new link.
  - Messages lets `student` read their own messages; composing stays staff-only.
- [ ] **Step 3:** Update `Registry::Navigation`'s `Family` items if the test shows a gap. Run the persona test from Task 2.4 again with the student's expected list.
- [ ] **Step 4: Run** the wide run. Commit and push. PR 4 is done when perigrin merges it.

---

## PR 5: Coverage test and the missing journeys

Branch from `main` after PR 4 merges.

### Task 5.1: Every workflow and page route has a journey

**Files:** `t/security/every-route-has-a-journey.t`, `t/playwright/journey-exclusions.json`

- [ ] **Step 1: Write the test.**
  - Collect every `workflows/*.y*ml` slug, and every GET route whose name does not end in a fragment suffix. Walk the router; exclude HTMX fragment routes (`admin_dashboard_*`, `parent_dashboard_*` children), `/.well-known/*`, `/mcp`, `/brand/logo/:sha`, and redirects.
  - For each, require either a `t/playwright/*.spec.js` that visits it, or an entry in `journey-exclusions.json` with a non-empty `reason`. A spec "visits" a route if its source contains the path or slug as a URL string, or calls `captureScreens(page, '<slug>/...')`.
  - Fail with the list of uncovered routes. An exclusion whose route no longer exists also fails.
- [ ] **Step 2: Seed the exclusions.** Exclude `attendance-check` and `entitlement-stripe-move` (background, reason: "run by a Minion job; 404 in a browser") and `registry-storefront` (served at `/` on the platform host). Nothing else; every remaining gap gets a journey.

### Task 5.2: Journeys for each gap, on tenant hosts

**Files:** one spec per gap, under `t/playwright/`. Seeding goes in `t/playwright/setup_*.pl` and the shared tenant-signup helper.

- [ ] **Step 1: One tenant-host fixture.** Extract the signup-through-the-funnel steps from `morgan.spec.js` into `journey_helpers.js` as `signUpTenant(page, testDB, state)`, returning `{ slug, adminId, staffId }`. Add `seedFamily(testDB, slug)`, which creates a parent with a child and a student, as the audit seed did (`copy_user` then `add_user` with the role). `morgan.spec.js` then calls the helper, so there is one copy.
- [ ] **Step 2: Write each journey.** Each drives the workflow from its nav link (open the Menu at phone size, click the item) to its completion page, on `http://<slug>.localhost:3001`. It asserts the result in the database through `queryJson`, calls `captureScreens` at every step, and asserts zero overflow. Gaps:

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
- [ ] **Step 3: Platform-host journeys.** In the payment, registration, dashboard and waitlist specs, check which journeys seed data on the platform tenant (`grep -ln "Tenant->platform" t/playwright/setup_*.pl`). Move them to a tenant host using `signUpTenant`, unless a journey is about the platform itself. This is the "108 of 154 ran on the platform host" finding.
- [ ] **Step 4: Run** `npx playwright test --project=chromium --trace off` and the wide `prove` run. Expected: all pass, and `t/security/every-route-has-a-journey.t` passes with only the seeded exclusions.
- [ ] **Step 5: Re-run the audit as a regression check.** Run with `UI_SCREENSHOTS=<dir>`, then `node t/playwright/screens-report.js <dir>`. Confirm zero overflow, and nav height ≤ 64px at phone width, on every captured screen. Publish the contact sheet to perigrin. Commit and push. PR 5 is done when perigrin merges it.

---

## Out of scope (tracked elsewhere)

- Retiring the older program-* workflows (the issue from Task 2.5).
- pvm bugs #785, #786 and #787 (environment, not app).
- Any tenant theme beyond name, logo and accent.
