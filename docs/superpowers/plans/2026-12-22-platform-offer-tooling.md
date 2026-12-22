# Platform Offer Tooling Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give the platform's own offer, Solo, a tool path. Shipped workflows come from a bundle that follows deploys. Platform versions are published through `offer-publishing`, and tenants move to newer terms through `platform-terms-change`. No later migration writes pricing.

**Architecture:**
- A bundle is a `registry.resources` row plus append-only membership rows.
- One SQL fragment, `OfferVersion->grants_sql`, defines "version V grants resource R at T", and every reader uses it.
- `workflow import` keeps the shipped-workflows bundle's membership current.
- Solo v7 (the last hand-written move) adds the bundle.
- After v7, every pricing change is a workflow whose steps call DAO methods.

**Tech Stack:** Perl 5.42, Object::Pad, Mojolicious, Mojo::Pg, PostgreSQL 16, sqitch, Test::More, Test::Registry::DB / Test::Registry::Postgres, Playwright only where a journey already exists.

**Spec:** `docs/superpowers/specs/2026-12-22-platform-offer-tooling-design.md`

## Global Constraints

- **Migrations:**
  - expand only per PR; `t/database/migrations-expand-only.t` must pass;
  - every new sqitch change goes in `sql/sqitch.plan`, with deploy/revert/verify scripts;
  - `sql/test-schema.sql` is regenerated (`t/database/schema-dump-current.t`).
- **Revert round-trip:** every new change is added to `@CHANGES` in `t/database/revert-round-trip.t`. Add words to `@SLUGS` from the SQL reserved list if `@CHANGES` outgrows it.
- **SQL placement:** no SQL outside `lib/Registry/DAO` (workflow steps count as DAO); `t/unit/no-sql-outside-dao.t`'s allowlist may only shrink.
- **Pricing tables:** bundles and membership are registry-only and excluded from `clone_schema`, like the other pricing tables.
- **Plan names:** no code branches on an offer or plan name. Resources are named (`payment processing`, `run:<slug>`, `bundle:shipped workflows`).
- **Test policy:**
  - 100% pass and pristine output;
  - no skipped or TODO tests;
  - no mocks of Registry code; Stripe stand-ins only via `local *Registry::Service::Stripe::*_async`.
- **Copy:** user-facing text says "tenant", never "studio".
- **Commits** end with the session trailer lines.
- **Test env:**
  ```
  PATH=/opt/perl-5.42.0/bin:$PATH EMAIL_SENDER_TRANSPORT=Test LANG=C.UTF-8 STRIPE_SECRET_KEY=ci_placeholder_not_a_stripe_key carton exec prove -l <file>
  ```

## Review Focus

1. **During a deploy, the old release reads only `offer_version_resources`.** After v7, a v6→v7 tenant must keep every workflow under both the old reader and the new one. Pinned in Task 4.
2. **A workflow deleted by a migration** must leave its bundle membership closed, not dangling, and stop granting at once. Pinned in Task 2.
3. **A tenant accepting terms twice, or racing two accepts,** must end with exactly one in-effect platform entitlement. Pinned in Task 7.
4. **Terms looked up for a time before a move** must return the old version's terms, and a refunded entitlement must still return none. Pinned in Task 7.
5. **A tenant admin (not an operator) who POSTs straight to `offer-publishing`** with a platform offer's id must be refused with nothing written. Pinned in Task 5.

---

## PR step 1: bundles (Tasks 1–3)

### Task 1: Bundle tables and the one "grants" rule

**Files:**
- Create: `sql/deploy/resource-bundles.sql`, `sql/revert/resource-bundles.sql`, `sql/verify/resource-bundles.sql`
- Modify:
  - `sql/sqitch.plan` (append `resource-bundles`)
  - `lib/Registry/DAO/OfferVersion.pm`
  - `t/database/revert-round-trip.t`
  - `sql/test-schema.sql`
  - the `clone_schema` exclusion list (wherever the pricing tables are excluded)
- Test: `t/database/resource-bundles.t`, `t/dao/offer-version-grants.t`

**Interfaces:**
- Produces:
  - table `registry.resource_bundle_members (bundle_id uuid NOT NULL REFERENCES registry.resources, resource_id uuid NOT NULL REFERENCES registry.resources, in_effect tstzrange NOT NULL)`, with:
    - a gist exclusion: no overlapping `in_effect` for the same `(bundle_id, resource_id)`;
    - trigger `resource_bundle_members_append_only`: an UPDATE may only set an unbounded upper bound once (`upper_inf(OLD.in_effect)`, and the new lower bound equals the old one); DELETE and TRUNCATE are refused.
  - `Registry::DAO::OfferVersion->grants_sql( $v, $r, %opt ) -> Str`, a SQL boolean that is true when version alias `$v` grants resource alias `$r`.
    - `%opt`: `site` (schema name, default unqualified) and `at` (SQL expression, default `now()`).
    - True when any of:
      - `$r.id = $v.resource_id`;
      - `$r.id` is in `$site.offer_version_resources` for `$v`;
      - `$r.id` is a member of `registry.resource_bundle_members`, in effect at `at`, of any bundle the first two clauses name.
    - The bundle table is always `registry.`-qualified: tenant versions never name registry bundles, so the clause is false there.

- [ ] **Step 1: Write the failing tests**

`t/database/resource-bundles.t`, deploying to `resource-bundles` with Test::Registry::Postgres as `t/database/retire-stale-workflows.t` does:
```perl
lives_ok { insert member(bundle, run_x, '[now,)') } 'a member opens';
throws_ok { insert member(bundle, run_x, '[now,)') } qr/conflicting key|exclusion/, 'no overlap';
lives_ok { close member at now() } 'an open member closes once';
throws_ok { reopen or re-close it } qr/append-only/, 'a closed member never changes';
throws_ok { DELETE FROM registry.resource_bundle_members } qr/append-only/;
throws_ok { TRUNCATE registry.resource_bundle_members } qr/append-only/;
ok !table_exists_in_cloned_tenant('resource_bundle_members'), 'not cloned into tenant schemas';
```
`t/dao/offer-version-grants.t`: a version whose set names bundle B, with B holding `run:x` from T1 to T2.
```perl
ok grants(v, 'run:x', at => T1+1s), 'granted while a member';
ok !grants(v, 'run:x', at => T2+1s), 'not after the membership closes';
ok grants(v, 'payment processing'), 'set members still granted';
ok grants(v2, 'r'), 'resource_id still granted';
```

- [ ] **Step 2: Run both; expect them to fail** (no such table; `grants_sql` undefined).

- [ ] **Step 3: Write the migration, then `grants_sql`.** Model the append-only trigger and the TRUNCATE guard on `offer_version_resources_no_truncate`. Add the table to the `clone_schema` exclusions alongside `offer_version_resources`.

- [ ] **Step 4: Run both tests, then `t/database/migrations-expand-only.t`, `revert-round-trip.t` and `schema-dump-current.t`; expect PASS.**

- [ ] **Step 5: Commit** — "Add resource bundles and the one rule for what a version grants".

### Task 2: Every reader uses `grants_sql`; membership follows deploys

**Files:**
- Create: `lib/Registry/DAO/ResourceBundle.pm`; `sql/deploy|revert|verify/workflow-delete-closes-membership.sql`
- Modify:
  - readers that join `offer_version_resources` to ask what a version grants: `lib/Registry/DAO/MeteringEvent.pm:97-99,122-124`, `Entitlement.pm:133-141`, `Tenant.pm:453-455,1210-1212`, `OfferVersion.pm:44,89,112,133,149,508`, `Resource.pm:190`, `WorkflowSteps/AdminDashboardOverview.pm:89`;
  - DB functions that ask the same question: `registry.entitlement_one_platform_term`, `entitlement_one_run_right`, `offer_versions_keep_platform_offer` and `offer_version_requires_purchase` (each is replaced, in the same migration, by a body that uses the bundle clause where it evaluates grants);
  - `OfferVersion->publish`'s check that allowances name covered resources, which uses the same rule (`grants_sql`, at publish time);
  - `lib/Registry/DAO.pm` (`import_workflows`, before `reconcile_granted_workflows`);
  - `t/priceops/solo-lists-every-shipped-workflow.t`.
- Test: `t/dao/resource-bundle-shipped.t`, `t/database/workflow-delete-closes-membership.t`

**Interfaces:**
- Consumes: `OfferVersion->grants_sql` (Task 1).
- Produces:
  - `Registry::DAO::ResourceBundle`:
    - `our $SHIPPED = 'bundle:shipped workflows'`;
    - `find_or_create( $class, $db, $name ) -> { id, name }`;
    - `open_members( $class, $db, $bundle_id, $at = undef ) -> [resource_id...]`;
    - `add_member( $class, $db, $bundle_id, $resource_id )`, which is a no-op if an open membership exists;
    - `end_member( $class, $db, $bundle_id, $resource_id )`, which closes at `now()`;
    - `sync_shipped( $class, $db ) -> { added => [...], ended => [...] }`.
  - `sync_shipped`'s member rule: `run:<slug>` for every `registry.workflows` row with `authored_by = 'registry'` and not `Registry::WorkflowDivergence::never_copied($slug)`.
  - Trigger `workflows_close_bundle_membership`: `AFTER DELETE ON registry.workflows` closes open memberships of `run:<OLD.slug>`.

- [ ] **Step 1: Write the failing tests**

`t/dao/resource-bundle-shipped.t`:
```perl
import_workflows(all);  my $r = ResourceBundle->sync_shipped($db);
is_deeply sorted(open_member_slugs()), sorted(shipped_less_never_copied()), 'members are the shipped workflows';
is_deeply ResourceBundle->sync_shipped($db), { added => [], ended => [] }, 'a second sync changes nothing';
ok !grep { never_copied($_) } open_member_slugs(), 'platform-only workflows are never members';
```
`t/database/workflow-delete-closes-membership.t`:
```perl
DELETE FROM registry.workflows WHERE slug = 'x';
ok !open_member('run:x'), 'membership closed';
ok !Workflow->can_run-for-a-bundle-holder('x'), 'stops granting at once';
```
Change `solo-lists-every-shipped-workflow.t`: for every shipped workflow, Solo's current version grants `run:<slug>` via `grants_sql` (not a raw join).

- [ ] **Step 2: Run them; expect them to fail.**

- [ ] **Step 3: Implement `ResourceBundle`.** Call `sync_shipped` from `import_workflows` inside the same transaction scope as the import's reconcile. Write the trigger migration. Replace each reader's join with `grants_sql`.

- [ ] **Step 4: Run the new tests and the full suite (`make test`); expect PASS** (every reader still answers the same for versions with no bundle).

- [ ] **Step 5: Commit** — "Read grants through one rule; keep the shipped-workflows bundle in step with deploys".

### Task 3: `resource-bundles` workflow

**Files:**
- Create:
  - `workflows/resource-bundles.yml` (`roles: [admin]`, `requires_holding: operator`; added to `never_copied`)
  - `lib/Registry/DAO/WorkflowSteps/BundleChoice.pm`
  - `lib/Registry/DAO/WorkflowSteps/BundleMembers.pm`
  - their templates under `templates/resource-bundles/`
- Modify: `lib/Registry/WorkflowDivergence.pm` (`%NOT_COPIED`), and the step-class allowlist (see `docs/decisions/002-workflow-step-class-allowlist.md`)
- Test: `t/controller/resource-bundles.t`

**Interfaces:**
- Consumes: `Registry::DAO::ResourceBundle` (Task 2).
- **Steps:**
  - `bundle`: choose an existing bundle, or name a new one (`bundle:` prefix added).
  - `members`: list run rights with checkboxes; on submit, `add_member` for each newly ticked and `end_member` for each newly unticked.
- **Rules:**
  - `$SHIPPED` is shown read-only: "kept in step with each deploy", and a submit for it is refused.
  - Every step refuses through `Registry::Guard::step_refusal( $db, $opt{requester}, 'operator' )`.

- [ ] **Step 1: Write the failing test.**
  - An operator creates `bundle:after-school`, adds `run:session-checkout`, then removes it; membership rows show one closed range.
  - A non-operator admin gets 403 on each step.
  - A POST naming `$SHIPPED` is refused and nothing is written.

- [ ] **Step 2: Run it; expect it to fail.**

- [ ] **Step 3: Implement the YAML, both steps and the templates** (design-system classes only, mobile-first).

- [ ] **Step 4: Run it, then `carton exec ./registry workflow import registry` and `t/security/workflow-roles-cover-every-workflow.t`; expect PASS.**

- [ ] **Step 5: Commit** — "Operators manage resource bundles through a workflow".

## PR step 2: Solo v7 and no more pricing in migrations (Task 4)

### Task 4: Solo v7 adds the bundle; migrations stop writing pricing

**Files:**
- Create:
  - `sql/deploy|revert|verify/solo-v7-bundle.sql`
  - `t/database/solo-v7-bundle.t`
  - `t/database/no-pricing-in-migrations.t`
- Modify: `sql/sqitch.plan`, `t/database/revert-round-trip.t`, `sql/test-schema.sql`

**Interfaces:**
- Consumes: the table and trigger (Tasks 1–2); the pattern of `sql/deploy/retire-stale-workflows.sql:132-218`.
- **Produces Solo v7** (`id = md5_uuid('solo-v7-bundle/version')`, the same derivation the earlier migrations use):
  - every `offer_versions` and `offer_version_payment_plans` column copied from v6, plus meters with labels and allowances;
  - resource set = v6's set ∪ {`bundle:shipped workflows`};
  - v6 superseded.
- **Seeds membership:** one open membership per `run:*` resource in v6's set.
- **Moves holders:** each active v6 holder's entitlement ends `expired` with `ended_reason = 'moved to Solo v7'` at T, and a new entitlement starts on v7 at T with the same plan and `terms_version`.

- [ ] **Step 1: Write the failing tests**

`t/database/solo-v7-bundle.t` (Test::Registry::Postgres, deploy to `solo-v7-bundle^`, seed a v6 holder, deploy):
```perl
is_deeply columns(v7, all offer_versions cols except id/version/timestamps), columns(v6, same), 'every column carried';
is_deeply plans(v7), plans(v6), 'every payment-plan column carried';
is_deeply meters_and_allowances(v7), meters_and_allowances(v6);
is_deeply granted_names(v7), [ sort @{granted_names(v6)}, 'bundle:shipped workflows' ], 'set plus bundle';
is_deeply open_member_names('bundle:shipped workflows'), run_rights_of(v6), 'membership seeded from v6';
ok holder_on(v7) && !holder_in_effect_on(v6), 'holder moved at one instant';
ok old_reader_sees_every_run_right(holder), 'the old release (offer_version_resources only) loses nothing';
throws_ok { deploy with a v6 holder whose entitlement links a payment } qr/payment/, 'refuses paid holders';
revert: v7 gone, v6 current again; revert refuses once a payment links a v7 entitlement;
```
`t/database/no-pricing-in-migrations.t`:
```perl
my @after = changes_after('solo-v7-bundle', 'sql/sqitch.plan');
my %ALLOW = ();   # change => reason; may only shrink
for my $c (@after) {
    next if $ALLOW{$c};
    unlike strip_comments(slurp("sql/deploy/$c.sql")),
        qr/\b(?:INSERT\s+INTO|UPDATE|DELETE\s+FROM)\s+registry\.(?:offers|offer_versions|offer_version_\w+|entitlements|resource_bundle_members)\b/i,
        "$c writes no pricing";
}
```
Also add a fixture subtest proving the regex catches each table.

- [ ] **Step 2: Run them; expect them to fail.**

- [ ] **Step 3: Write `solo-v7-bundle.sql`.** Mirror `retire-stale-workflows.sql`'s copy, equality guard and move. Widen the guard to every column. Seed membership before the move. Handle meter Stripe ids exactly as `retire-stale-workflows` did for v6. Its header says it is the last migration that moves holders and points at this spec.

- [ ] **Step 4: Run both tests and the database suite (`prove -lr t/database`); expect PASS.**

- [ ] **Step 5: Commit** — "Solo v7 grants shipped workflows through a bundle; no later migration writes pricing".

## PR step 3: operators publish platform versions (Task 5)

### Task 5: `offer-publishing` versions platform offers

**Files:**
- Modify:
  - `lib/Registry/DAO/WorkflowSteps/OfferBasics.pm` (`_sells` and the offers list)
  - `lib/Registry/DAO/WorkflowSteps/PublishOfferVersion.pm:113-119` (the refusal goes)
  - `lib/Registry/DAO/OfferVersion.pm`
  - `t/lib/Test/Registry/SoloVersion.pm` (`publish_solo_version` uses `draft`/`publish` only; the raw `UPDATE` at :34 goes)
  - `t/user-journeys/alex/05-publish-solo-version.t`
  - `docs/guides/publishing-offers.md` §5
  - `docs/architecture/priceops-model.md:155-159,190-193,432`
- Test: `t/dao/offer-version-copy-forward.t`, `t/controller/offer-publishing-platform-offer.t`

**Interfaces:**
- Produces:
  - `Registry::DAO::OfferVersion->copy_forward_terms( $class, $db, $version_id ) -> HashRef`, which returns a `$terms` hash for `draft`. It carries:
    - the resource, resource set or bundle;
    - every plan field in `@PLAN_FIELDS`;
    - policies, conditions and allowances;
    - meters with `@METER_FIELDS`.
  - `PublishOfferVersion` builds its terms as `copy_forward_terms` overlaid with the run's price and plans.
  - Platform offer: an offer whose current version grants `payment processing` (`grants_sql`). Publishing one requires `step_refusal($db, $opt{requester}, 'operator')` to pass.

- [ ] **Step 1: Write the failing tests**

`t/dao/offer-version-copy-forward.t`:
```perl
my $t = OfferVersion->copy_forward_terms($db, $solo_v7);
my $v8 = OfferVersion->draft($db, $SOLO, $t); OfferVersion->publish(...);
is_deeply everything_but_ids(v8), everything_but_ids(v7), 'a straight copy is identical';
```
`t/controller/offer-publishing-platform-offer.t`:
```perl
# operator, on the registry tenant: Solo appears in offer-basics; fee 2.5% -> 2.0% publishes v8
ok solo_current_is(v8) && fraction(v8) == 0.02;
ok existing_holder_still_on(v7), 'existing tenants keep what they agreed to';
ok new_signup_gets(v8), 'new signups get the new version';
# tenant admin without operator POSTs offer_id=$SOLO to each step
is status, 403; ok !new_version_written, 'refused, nothing written';   # Review Focus 5
```
`alex/05`: publish through the screens, not the helper. Assert the existing holder is unchanged and a new signup gets the new version.

- [ ] **Step 2: Run them; expect them to fail.**

- [ ] **Step 3: Implement `copy_forward_terms`.**
  - Lift the refusal.
  - List offers with a set or bundle in `OfferBasics` when the run's tenant is registry.
  - Add the operator gate.
  - Rewrite the helper and fix the docs.

- [ ] **Step 4: Run them and the full suite; expect PASS** (every test using `publish_solo_version` still passes).

- [ ] **Step 5: Commit** — "Operators publish platform offer versions through offer-publishing".

## PR step 4: tenants accept newer terms (Tasks 6–7)

### Task 6: `Tenant->move_platform_terms`

**Files:**
- Modify: `lib/Registry/DAO/Tenant.pm` (extract the copy/reconcile body of `accept_platform_offer` into `_copy_granted_workflows( $class, $db, $tenant, $version_id, $rulings )`, which both callers use)
- Test: `t/dao/tenant-move-platform-terms.t`

**Interfaces:**
- Produces: `Registry::DAO::Tenant->move_platform_terms( $class, $db, $tenant, $grant ) -> { entitlement, ended, workflows }`.
  - `$grant` is `{ offer_version_id, payment_plan_id }`.
  - In one transaction, under the `platform_entitlement:<tenant id>` advisory lock:
    - end the in-effect platform entitlement `expired`, reason `moved to platform version <id>`;
    - `Entitlement->accept` the new one at the same `now()`;
    - `_copy_granted_workflows`.
  - Refuses (`Registry::DAO::Entitlement::Refused`) when:
    - the target is not a current published platform version;
    - the tenant already holds the target version;
    - the plan is not the target's;
    - the tenant holds no platform terms (signup is `accept_platform_offer`).
  - Makes no assumption that a version has exactly one plan (spec, Follow-on).

- [ ] **Step 1: Write the failing test**
```perl
my $r = Tenant->move_platform_terms($db, $t, { offer_version_id => $v8, payment_plan_id => $p8 });
is $r->{ended}->state, 'expired'; is upper(ended in_effect), lower(new in_effect), 'one instant';
is count_in_effect_platform_entitlements($t), 1;
throws_ok { move again to v8 } 'Registry::DAO::Entitlement::Refused', 'already holds it';
throws_ok { move to superseded v7 } qr/current/;
throws_ok { move with v7's plan id onto v8 } qr/plan/;
# two concurrent moves (two connections, the second blocks on the lock) end with exactly one in effect   # Review Focus 3
```

- [ ] **Step 2: Run; expect fail. Step 3: Implement. Step 4: Run it plus `t/priceops/one-platform-entitlement.t`; expect PASS. Step 5: Commit** — "Move a tenant to newer platform terms through one DAO path".

### Task 7: `platform-terms-change` workflow; terms at a past time

**Files:**
- Create:
  - `workflows/platform-terms-change.yml` (`roles: [admin]`; shipped, so it becomes a bundle member at import)
  - `lib/Registry/DAO/WorkflowSteps/PlatformTermsReview.pm`
  - `lib/Registry/DAO/WorkflowSteps/PlatformTermsAccept.pm`
  - `templates/platform-terms-change/*.html.ep`
- Modify:
  - `lib/Registry/DAO/OfferVersion.pm` (`platform_terms_row_for_tenant` no longer uses `in_effect_sql`; it uses `e.state IN ('active','expired') AND e.in_effect && tstzrange(at,at,'[]')`)
  - the tenant dashboard link to the workflow when a newer version exists
  - `docs/guides/publishing-offers.md` and `docs/architecture/priceops-model.md` (spec §8: which changes move tenants and which don't, and `platform-terms-change`)
- Test: `t/controller/platform-terms-change.t`, `t/priceops/platform-terms-resolver.t` (extend)

**Interfaces:**
- Consumes: `Tenant->move_platform_terms` (Task 6); `PlatformTerms::platform_offers_to_tenants` for "current".
- **`review` step:**
  - Shows the tenant's terms beside the current platform version's: price, fee as a percent, allowances, meter prices.
  - Shows the changes only.
  - Shows "You're on the current terms" when nothing is newer.
- **`accept` step:** calls `move_platform_terms` and shows the result.

- [ ] **Step 1: Write the failing tests**
```perl
# tenant admin on v7, v8 current: review lists 'Share of sales: 2.5% → 2.0%'; accept moves; dashboard link gone
# tenant admin on v8: review says current, accept refused
# non-admin: 403
# resolver: after the move, terms at (move time - 1 day) are v7's      # Review Focus 4
# resolver: a refunded platform entitlement resolves to no terms at any time
```

- [ ] **Step 2: Run; expect fail. Step 3: Implement. Step 4: Run them, the full suite and `npx playwright test t/playwright/ui-walkthrough.spec.js` (add the two pages to its list); expect PASS. Step 5: Commit** — "Tenants review and accept newer platform terms".

---

## PR mapping

| PR | Tasks | Gate |
|---|---|---|
| 1 Bundles | 1, 2, 3 | Opus review (TIER_2: changes what every entitlement grants) |
| 2 Solo v7 | 4 | Opus review (TIER_2: moves holders, money-adjacent) |
| 3 Publish | 5 | Opus review (TIER_2: who can change pricing) |
| 4 Accept | 6, 7 | Opus review (TIER_2: moves entitlements) |
