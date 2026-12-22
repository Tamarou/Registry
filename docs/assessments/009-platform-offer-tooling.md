# ABOUTME: Minute of the crochet:assess session on ADR 009 (platform offer tooling), held 2026-12-22.
# ABOUTME: Records the recommendation, the three axes, the full findings ledger, each round, and the residuals carried to refinement.

# Assessment minute: ADR 009, Platform Offer Tooling

**Recommendation: accept**

| | |
|---|---|
| Subject | `docs/decisions/009-platform-offer-tooling.md` and its design `docs/superpowers/specs/2026-12-22-platform-offer-tooling-design.md` |
| Revisions | Round 1 read `78c04052`; round 2 `3c0e1852`; round 3 `d946c8b7`; round 4 `5c4eae13`; round 5 `075118c0`. Later commits (`1a8422e1`, `492206f8`) change only ADR 010 and its design; the two subject files are identical at them. |
| Session date | 2026-12-22 |
| Outcome | Converged in round 5 of the bound of 8. All seven participants recommend accept in round 5. None holds a blocking finding, none raised one in round 5 (the fresh reader included), none promoted one. |
| Findings | 105 rows. 104 findings and one check its raiser classed "none" (N10). 20 blocking (19 raised blocking, 1 promoted: C7), all released by their raisers. 84 residual: 15 released, 69 open and carried to refinement. |

The recommendation is the participants'. This minute was written by the session's drafter, who held no view on the subject, raised no finding and judged none. Every statement of evidence below is taken from a participant's report and is attributed to it. Classifications are as each raiser declared them, and only a raiser released its own finding.

ADR 009's Status line at `075118c0` reads "Proposed". ADR 004's header carries "Amended by: ADR 009 (proposed 2026-12-22)", which A12 asks to be updated at acceptance. This minute changes neither.

## Who sat

| role | participant | rounds |
|---|---|---|
| lens | codebase (ids C) | 1 to 5 |
| lens | architecture (ids A) | 1 to 5 |
| lens | direction and spec quality (ids D; N from round 2) | 1 to 5 |
| fresh reader | round-2 reader (ids F) | fresh in 2; resumed 3 to 5 |
| fresh reader | round-3 reader (ids G) | fresh in 3; resumed 4 and 5 |
| fresh reader | round-4 reader (ids H) | fresh in 4; resumed 5 |
| fresh reader | round-5 reader (ids J) | fresh in 5 |
| author | revised the subject between rounds; wrote a response after each of rounds 1 to 4 | |
| drafter | wrote this minute | |

All participants ran on the fable model; the drafter ran on opus. Each fresh reader read the subject without opening earlier reports, the author's responses or the ledger. Resumed participants read the subject first, then the other reports and every residual row, then the author's response, then the diff, and declared their bias toward finding their own bar met. In round 5 the architecture lens reports one slip in that order: it opened `author-response-4.md` before the round-4 reports, and says it does not think the four-line response steered its reading.

## The three axes

### 1. Codebase: does the decision agree with the code as it stands?

Answer as the participants left it: aligned.

- Codebase lens, round 5: accept. The round's one edit ("wherever a registry workflow is created (import and Workflow Builder)") is true of the code: the trigger is `AFTER INSERT ON registry.workflows`, and import (`lib/Registry/DAO.pm:136`) and `CreateWorkflow` (`lib/Registry/DAO/WorkflowSteps/CreateWorkflow.pm:41`) are the only production code that inserts a registry workflow. Its probe `probe-v6-vs-files.t` found v6's 24 run rights equal to the 24 shipped files (non-draft, less `never_copied`).
- Round-5 fresh reader (J): "Codebase — aligned." The deploy order the design reasons from is real (sqitch, then import, then start; `docker-entrypoint.sh:44-61`); keeping v6's list on v7 protects the pre-009 release, whose readers and reconcile read only `offer_version_resources`.
- How it was reached: four statements about today's code were found false and corrected. Pricing tables "excluded from `clone_schema`" (C1, A3; the codebase lens's probe showed every table is cloned); a Perl `grants_sql` replacing joins in database functions (C2, A2, D2); "the import's transaction" (C7; each file imports in its own transaction); registry's run rights replaced "at import" when the trigger fires on every insert (H1). In round 4 the codebase lens recorded one of its own checks as wrong ("the old container cannot restart once the database is ahead of it" holds only when the newer release added a migration), which bears on G5.
- Open on this axis (residual): the tenants' run-right path refuses an existing `run:<slug>` resource (C21, J1 and others); tests that create registry workflows directly lose their right when the trigger goes (C22).

### 2. Architecture: does the decision agree with the decisions in force?

Answer as the participants left it: aligned.

- Architecture lens, round 5: accept. The round-5 edit "brings the decision back into line with ADR 004 (b)" ("one rule for every author"). ADR 010 at HEAD still relies on Decision 3's named exception ("no version is published, no holder moves").
- Round-5 fresh reader: "Architecture — aligned." It amends ADR 004 (a) openly and keeps the 2026-11-26 ruling (the bundle is named in the version); pillar 1 holds for the version row; no SQL leaves the DAO; ADRs 003 and 006 are untouched.
- How it was reached: the subject first did not say it amends ADR 004 (a) (A1, C4); operator-edited bundles could change a published grant (A4, D3), answered by fixing membership once a published version names a bundle; members "never a metered resource" was false of the code (A10, C16).
- Open on this axis (residual): ADR 004's deferred question (how holders move) is settled but not named (A12); the "re-express" exception must work under the immutability triggers, which lands on ADR 010 (C19, N11).

### 3. Direction: is this where the repository is going, and is it stated so that it can be built?

Answer as the participants left it: aligned.

- Direction lens, round 5: accept. "The direction is right: this is the problem to solve before real tenants hold Solo, and ADR 010 as narrowed still builds on it cleanly."
- Round-5 fresh reader: "It closes pillar 5 for the one offer no tool could change, bans the pattern with a test, and leaves one grants rule for ADR 010 to build on."
- How it was reached: Decision 3 first called v7 "the last" pricing migration while ADR 010 planned a v8 (D1); ADR 010 was changed to move no holder and Decision 3 now names a re-expression exception. The direction lens noted in round 3 that each round added work to the decision (N7).
- Open on this axis (residual): a ruling from perigrin is still needed on a change that is neither a workflow list nor a price (D6); the plan is the round-1 text and must be regenerated (A13, N7).

## The ledger

Every finding id from every report. Status is what the raiser last declared. "Open" rows are residuals carried to refinement. The revision column is the revision at which that status was declared. Paths are relative to the repository root. Probes under the session's scratch directory (`codebase/`, `fresh2/`) are not part of the repository.

| id | raiser | round | blocking or residual | section | consequence if it ships | evidence (short) | status | revision |
|---|---|---|---|---|---|---|---|---|
| C1 | codebase | 1 | blocking | Design §1 "excluded from `clone_schema` as the pricing tables are" | Builder looks for an exclusion list that does not exist, or invents one; decides how the one rule is written. | `sql/test-schema.sql:231-236`; probe `probe-clone.t` (`probe.resource_bundle_members` cloned) | released r2 by raiser | 3c0e1852 |
| C2 | codebase | 1 | blocking | Decision 2 (`OfferVersion->grants_sql` replaces joins in DB functions) | A Perl fragment cannot serve plpgsql triggers; functions keep their own copies. | six DB functions carry the join (`sql/test-schema.sql:595-1343`); tenant-schema readers | released r2 by raiser | 3c0e1852 |
| C3 | codebase | 1 | blocking | Design §2 "bundle starts empty" vs §3 seeding | ~24 memberships open before any workflow row; import must close from members, not rows. | `sql/deploy/solo-grants-workflow-set.sql`; probe: 26 in set, 0 workflow rows | released r2 by raiser | 3c0e1852 |
| C4 | codebase | 1 | blocking | Context; Decision 1 (ADR 004 (a) not superseded) | Two accepted ADRs say opposite things on later workflows. | `docs/decisions/004-...md:20-41`; resource-set guard message | released r2 by raiser | 3c0e1852 |
| C5 | codebase | 1 | residual | Design §1 reader list | List omits `Tenant->holds`; reconcile would disable bundle-only workflows. | `grep offer_version_resources lib` (16 sites, 7 named) | released r2 by raiser (list removed) | 3c0e1852 |
| C6 | codebase | 1 | residual | Design §3 "no moment in the deploy sees a tenant lose a workflow" | Old worker's sweep disables workflows first shipped in the v7 release until it stops. | `lib/Registry/DAO/Tenant.pm:1262-1290` | open | 075118c0 |
| C7 | codebase | 1 | residual; promoted to blocking by C (and held by D) in r2 | Design §2 "It runs in the import's transaction"; Decision 1 | A partial import or a failed file closes memberships; reconcile disables the workflow in every tenant. | `lib/Registry/DAO.pm:131-153`; `Command/workflow.pm:105-112` | promoted by C and D r2; released r3 by C and D | d946c8b7 |
| C8 | codebase | 1 | residual | Design §2 `AFTER DELETE` trigger | Cloned to tenant schemas; a `replace` ruling in one tenant closes membership for all without a schema guard. | `sql/test-schema.sql:1480-1489`; `Tenant.pm:1292-1296` | open | 075118c0 |
| C9 | codebase | 1 | residual | Decision 1 / design §3 "harmless" explicit list | A v6-listed workflow leaving by draft or `never_copied` stays granted for ever. | `Tenant.pm:1279`; design §4 copy forward | open | 075118c0 |
| C10 | codebase | 1 | residual | Design §4 test helper "is deleted" | Helper publishes through the DAO and is used by 86 test files. | `t/lib/Test/Registry/SoloVersion.pm:8,21-37` | open | 075118c0 |
| C11 | codebase | 1 | residual | Design §4 "the platform-offer guard keeps tenants away" | Misdescribes the guard; schema and admin check do that. | `sql/test-schema.sql:1207-1238`; `PublishOfferVersion.pm` | open | 075118c0 |
| C12 | codebase | 1 | residual | Design §4 copy-forward of allowances | Step rebuilds `policies` and drops allowances; new work in the step. | `PublishOfferVersion.pm:77-86,165-171` | open | 075118c0 |
| C13 | codebase | 1 | residual | Decision 3 ban test; `registry_holds_run_right` | A trigger function writes offers and versions outside the tools. | `sql/test-schema.sql:1269-1316` | released r3 by raiser (answered by scope) | d946c8b7 |
| C14 | codebase | 1 | residual | Decisions 2, 3, 5 | Decision carries method, test and trigger names (cause of C2). | ADR Decisions 1-5 | open (partly answered) | 075118c0 |
| C15 | codebase | 1 | residual | Context "every move of holders" | v1 to v2 moved nobody; nit. | `solo-grants-workflow-set.sql:58-75` | open | 075118c0 |
| A1 | architecture | 1 | blocking | Header and Context (no "supersedes"); Decision 1 | ADR 004 (a) stays in force saying the opposite. | `004-...md:23-27,41-48` | released r2 by raiser | 3c0e1852 |
| A2 | architecture | 1 | blocking | Decision 2 `grants_sql` | One Perl fragment plus N SQL copies that drift. | `offer-version-resource-set.sql`, `workflow-run-entitlements.sql`, `registry-run-right-at-import.sql` | released r2 by raiser | 3c0e1852 |
| A3 | architecture | 1 | blocking | Design §1 "excluded from `clone_schema`" | False claim the plan builds on; two rules for tenant readers. | `metering-events-holder-in-registry.sql:140-150`; `priceops-model.md:227-241` | released r2 by raiser | 3c0e1852 |
| A4 | architecture | 1 | blocking | Decision 1 "Other bundles" in `resource-bundles` | Operator edit changes every published version's grant with no acceptance. | `offer-version-resource-set.sql:31-36`; pillar 1 | released r2 by raiser | 3c0e1852 |
| A5 | architecture | 1 | residual | Decisions 1-6 | Plan material in the decision. | ADR Decisions 1, 2, 3, 5 | open (partly answered) | 075118c0 |
| A6 | architecture | 1 | residual | Consequences (`grants_sql` and ADR 010's pause) | A proposed decision fixes another's shape. | `010-payment-systems.md:71` | released r2 by raiser | 3c0e1852 |
| A7 | architecture | 1 | residual | Decision 3 vs delete trigger | Migration deleting a workflow changes grants unseen; ADR 010 needs allowlist. | design `:136-138,232-239` | released r2 by raiser | 3c0e1852 |
| A8 | architecture | 1 | residual | Decision 3 "keeping v6's explicit list" | List is permanent; non-delete retirement grants on. | design `:157-159` | open | 075118c0 |
| A9 | architecture | 1 | residual | Decision 6 "ended-by-move" | Not a model state; say `expired` with a reason, or add a state. | `priceops-model.md:121-124` | open | 075118c0 |
| D1 | direction | 1 | blocking | Decision 3 "last migration"; design §3, §6 | ADR 010's v8 is a sixth hand-written move; allowlist non-empty on arrival. | `payment-systems-design.md:235-242`; `010-...md:78-79` | released r2 by raiser | 3c0e1852 |
| D2 | direction | 1 | blocking | Decision 2 `grants_sql` | Triggers and DAO diverge on what a version grants. | plan `:68,110`; DB function copies | released r2 by raiser | 3c0e1852 |
| D3 | direction | 1 | blocking | Decision 1 "Other bundles" | Ruling extended past the case it covers; allowance can be stranded. | design `:103-125`; plan Task 3 | released r2 by raiser | 3c0e1852 |
| D4 | direction | 1 | blocking (small) | Design §4 "registry admin alone is not enough" | False: operators are exactly registry admins today. | `Guard.pm:33-45`; `Tenant.pm:353-367,465-475` | released r2 by raiser | 3c0e1852 |
| D5 | direction | 1 | residual | Decisions 2, 3, 5 | Plan material in the decision. | ADR `:51-64,70-72` | open | 075118c0 |
| D6 | direction | 1 | residual | Rulings bullet 2; "The rule" | No rule for a third kind of change (new non-workflow resource, policy, `/terms`). | `solo-v5-metering.sql:1`; `MeteringEvent.pm:19` | open (needs perigrin's ruling before ADR 010) | 075118c0 |
| D7 | direction | 1 | residual | Non-goal 1; Consequences | No sunset path; one holder pins legacy shapes. | design `:47-48`; `010:80-82` | open | 075118c0 |
| D8 | direction | 1 | residual | Decision 3; design §3, §4 | v6 list copied forward; Goal 1 holds only for deletion. | `Tenant.pm:1205-1215` | open | 075118c0 |
| D9 | direction | 1 | residual | Decision 5; design §5 | Stripe timing on a move, version pinning, signup crossing a publish. | `Job/MeterBillingSetup.pm:1,26-28` | open | 075118c0 |
| D10 | direction | 1 | residual | Consequences "Pillar 5 holds for the platform offer" | Platform's self-offers still published by a plpgsql trigger. | `registry-run-right-at-import.sql:17-62` | open (raiser has not released; F1's fix addresses its matter, per C and F) | 075118c0 |
| C16 | codebase | 2 | blocking (small) | Design §1 "never a priced or metered resource" vs allowance bullet | Run rights are metered; a literal trigger refuses every member. | `Workflow.pm:208-217`; `t/dao/can-run.t:48` | released r3 by raiser | d946c8b7 |
| C17 | codebase | 2 | blocking (small) | Design Goal 4 and §3 vs §6, Decision 3 | ADR 010's migration forbidden by goals, allowed by §6. | design `:43,166-167` vs `:246-251` | released r3 by raiser | d946c8b7 |
| C18 | codebase | 2 | residual | Decision 2 "in every schema" | `sync_tenant_code` strips `registry.`; function needs its schema passed in. | `sql/test-schema.sql:1419-1421` | open | 075118c0 |
| C19 | codebase | 2 | residual | Decision 3 "re-express already-published terms" | Immutability triggers refuse changes to published rows; must be new tables. | `sql/test-schema.sql:947-954,1056,1158-1164` | open | 075118c0 |
| C20 | codebase | 2 | residual | Design §1 fixed membership | Exemption key and where the check lives unstated. | design `:107-118,127-128` | open | 075118c0 |
| A10 | architecture | 2 | blocking (small) | Design §1 `:106` vs `:127-128` | Same as C16; a literal builder refuses Solo v7. | `solo-v5-metering.sql:2,64`; `Workflow.pm:216,232` | released r3 by raiser | d946c8b7 |
| A11 | architecture | 2 | residual | Decision 1 delete trigger vs fixed bundles | Trigger could close members of fixed bundles; enforcement of "fixed" unstated. | design `:107-110,139-141` | open | 075118c0 |
| A12 | architecture | 2 | residual | "Amends" line | ADR 004's deferred holder-move question settled but not named; "(proposed)" in 004 to update. | `004-...md:8,45-50` | open | 075118c0 |
| A13 | architecture | 2 | residual | Plan (context) | Plan still has `grants_sql`, "excluded", a not-cloned test; must be regenerated. | plan `:9,26,68,86,98,110` | open | 075118c0 |
| A14 | architecture | 2 | residual | Goal 4 vs §6 | Same as C17 (raised residual). | design `:43` vs `:246-249` | released r3 by raiser | d946c8b7 |
| N1 | direction | 2 | residual | Design §1 `:106` vs `:127-128` | Same matter as C16/A10. | `git diff` adds `:106` | released r3 by raiser | d946c8b7 |
| N2 | direction | 2 | residual | Goal 4 vs §6 | Same matter as C17. | as cited | released r3 by raiser | d946c8b7 |
| N3 | direction | 2 | residual | Cross-document | ADR 010 and the plan still describe `grants_sql`. | plan greps; `010-...md:70` | released r5 by raiser (for the decision; plan part carried under A13) | 075118c0 |
| N4 | direction | 2 | residual | Decision 1 / design §1 shipped bundle exception | How the shipped bundle is identified, and that `resource-bundles` refuses it, unstated. | design `:107-110` | open | 075118c0 |
| F1 | fresh (round 2) | 2 | blocking | Decision 1 "publishes no version"; Consequences; Goal 1 | `workflow_registry_run_right` still drafts and publishes in SQL on every registry workflow insert. | `registry-run-right-at-import.sql:17-77`; probe `fresh2/ship.t` (versions 15 -> 16) | released r3 by raiser | d946c8b7 |
| F2 | fresh (round 2) | 2 | residual | Goal 4 vs §6 | Same matter as C17. | design `:43` vs `:246-251` | released r3 by raiser | d946c8b7 |
| F3 | fresh (round 2) | 2 | residual | Decision 3, 4; design §3 | Explicit list permanent; non-delete retirement revokes nothing. | `Tenant.pm:1284-1294` | open | 075118c0 |
| F4 | fresh (round 2) | 2 | residual | Decision 4; design §4 (operator edits price) | Solo published above $0 leaves signup with no offer; guard does not check price. | `OfferVersion.pm:143-160` (`price_cents = 0`); `sql/test-schema.sql:1206-1238` | open | 075118c0 |
| F5 | fresh (round 2) | 2 | residual | Decision 2 with Decision 1 | Membership opening can give a second active run right with no trigger firing. | `sql/test-schema.sql:639-671` | open | 075118c0 |
| F6 | fresh (round 2) | 2 | residual | Decision 5 "same workflow copying as signup" | A replace-ruled copy with runs rolls back the accept. | `Tenant.pm:1180-1193,1296-1298` | open | 075118c0 |
| F7 | fresh (round 2) | 2 | residual | Design §3 guard "v7's grants equal v6's" | v7 also grants the bundle resource; cannot pass literally. | design `:119-122,174-175` | open | 075118c0 |
| F8 | fresh (round 2) | 2 | residual | Decision 1 delete trigger vs fixed membership | Conflict unless scoped to the shipped bundle. | ADR `:58-64`; design `:139-141` | open | 075118c0 |
| F9 | fresh (round 2) | 2 | residual | ADR as a whole | Mechanics in the decision. | ADR `:39-40,59,72,82` | open | 075118c0 |
| C21 | codebase | 3 | residual | Design §2 "the same DAO path tenants' workflows use" | `grant_own_run_right` dies when `run:<slug>` exists; import fails every v6 workflow. | probe `probe-own-right.t` ("already has a run right here"); `Workflow.pm:200-217` | open | 075118c0 |
| C22 | codebase | 3 | residual | Design §2 "the trigger goes" | Other inserters (tests; Builder) lose their right; dropping functions is a contract. | `Workflow.pm:185-192`; 69 test files; `migrations-expand-only.t:22,44` | open (production half answered r5) | 075118c0 |
| C23 | codebase | 3 | residual | Decision 1 "publishes no version" beside registry's DAO publish | Literal clash; sense plain. | ADR Decision 1; design `:37-38` | released r4 by raiser | 5c4eae13 |
| A15 | architecture | 3 | residual | Decision 1; Goal 1 | Same matter as C23. | `Workflow.pm:200-224` | released r4 by raiser | 5c4eae13 |
| A16 | architecture | 3 | residual | Design §2 "the same DAO path" | Needs idempotent form, every inserter, and the trigger's tenant clones. | `registry-run-right-at-import.sql:11-37`; `migrations-expand-only.t` | open (every-inserter part answered r5) | 075118c0 |
| N5 | direction | 3 | blocking (small) | Decision 1 "publishes no version"; Goal 1 | A test written from Goal 1 fails on the first shipped workflow. | `Workflow.pm:200-226` | released r4 by raiser | 5c4eae13 |
| N6 | direction | 3 | residual | Design §2 "the same DAO path" | Same as C21 plus meter shape, 65 test files, cloned trigger. | `Workflow.pm:203-204,216` | open | 075118c0 |
| N7 | direction | 3 | residual | Scope | Each round added work; plan and its PR mapping stale. | `git log 78c04052..HEAD -- docs/superpowers/plans` empty | open | 075118c0 |
| G1 | fresh (round 3) | 3 | blocking | Design §2 "Members" (opened by row, closed by file; false test claim) | A Builder-made registry workflow copied into every tenant and opened/closed each boot. | `t/priceops/solo-lists-every-shipped-workflow.t:18-20`; `CreateWorkflow.pm:38-53` | released r4 by raiser | 5c4eae13 |
| G2 | fresh (round 3) | 3 | residual | Decision 1 "at import" | Trigger fires on every insert; Builder-made registry workflows lose their right. | `CreateWorkflow.pm:51-57` | released r5 by raiser | 075118c0 |
| G3 | fresh (round 3) | 3 | residual | Decision 1 "publishes no version" | Same matter as N5. | `Workflow.pm:206-222` | released r4 by raiser | 5c4eae13 |
| G4 | fresh (round 3) | 3 | residual | Decision 3, 4 | v6 list for ever; test passes while Solo grants a retired workflow. | design §3 | open | 075118c0 |
| G5 | fresh (round 3) | 3 | residual | Decision 1 "a complete, error-free import" | An older release restarting during overlap closes newly shipped memberships until a newer process boots. | `lib/Registry.pm:1203-1208`; `docker-entrypoint.sh:58` | open | 075118c0 |
| G6 | fresh (round 3) | 3 | residual | Design §3 "no moment in the deploy" | Same matter as C6. | `Tenant.pm:1276-1289` | open | 075118c0 |
| G7 | fresh (round 3) | 3 | residual | Decision 2 vs `entitlement_one_run_right` | Same matter as F5. | `workflow-run-entitlements.sql:87-116` | open | 075118c0 |
| G8 | fresh (round 3) | 3 | residual | Decision 3 "compares every column" | Literally unpassable. | none cited | open | 075118c0 |
| G9 | fresh (round 3) | 3 | residual | Decision 1 "Other bundles"; design §4 | No tool path lets a later version name a different bundle. | design §4 | open | 075118c0 |
| F10 | fresh (round 2) | 3 | residual | Decision 1; Goal 1; Consequences | Same matter as N5. | `Workflow.pm:206-217` | released r4 by raiser | 5c4eae13 |
| F11 | fresh (round 2) | 3 | residual | Design §2 "the trigger goes" | `CreateWorkflow` relies on the trigger; Builder rows and membership. | `CreateWorkflow.pm:51-57` | released r5 by raiser | 075118c0 |
| F12 | fresh (round 2) | 3 | residual | Design §2 "the same DAO path" | Same as C21; two version shapes coexist. | `Workflow.pm:202-217` | open | 075118c0 |
| C24 | codebase | 4 | residual | Design §2 "never by `registry.workflows` rows" vs delete trigger | Delete-and-rebuild migration closes a shipped member and leaves a history gap. | `sql/deploy/rebuild-stale-location-management.sql:1-2,40-42` | open | 075118c0 |
| C25 | codebase | 4 | residual (nit) | Decision 1 "an offer tenants hold" | Registry tenant holds its own offer. | `sql/test-schema.sql:1284,1311-1314` | open | 075118c0 |
| A17 | architecture | 4 | residual | Design §2 `:137-138` vs delete trigger | Same matter as C24. | as cited | open | 075118c0 |
| N8 | direction | 4 | residual | Design §2; Approach A "changes membership only" | Same matter as C24; Approach A sentence predates the DAO move. | design `:73-74,137-138,154-156` | open | 075118c0 |
| N9 | direction | 4 | residual | Design §2 with §3 seeding | A v6 slug with no file makes v7's guard false one step later. | design `:157-160,189-190` (C's r5 probe: sets equal today) | open | 075118c0 |
| H1 | fresh (round 4) | 4 | blocking | Decision 1 "at import"; design §2 "at every import" | Registry Builder workflow gets no run right; breaks ADR 004 (b). | `registry-run-right-at-import.sql:75-77`; `CreateWorkflow.pm:52-58` | released r5 by raiser | 075118c0 |
| H2 | fresh (round 4) | 4 | residual | Design §2 "never by rows" vs delete trigger | Same matter as C24; brief loss for a bundle-only workflow. | `rebuild-stale-location-management.sql` | open | 075118c0 |
| H3 | fresh (round 4) | 4 | residual | Decision 3; design §3, §4 | Same matter as F3; no contract step. | `Tenant.pm:1204-1215` | open | 075118c0 |
| H4 | fresh (round 4) | 4 | residual | Design §3 "no moment in the deploy" | Same matter as C6. | `Job/ExpireEntitlements.pm:41` | open | 075118c0 |
| H5 | fresh (round 4) | 4 | residual | Decision 3 "compares every column" | Same matter as G8/F7. | `retire-stale-workflows.sql:132-183` | open | 075118c0 |
| H6 | fresh (round 4) | 4 | residual | Decision 2 | Same matter as F5. | `workflow-run-entitlements.sql:88-112` | open | 075118c0 |
| H7 | fresh (round 4) | 4 | residual | Design §2 "the same DAO path" | Same as C21; a meter on registry's own runs is unruled. | `Workflow.pm:200-225` | open | 075118c0 |
| H8 | fresh (round 4) | 4 | residual | Design §4 platform-offer guard | Same matter as C11. | `platform-offer-to-tenants-guard.sql:19-53` | open | 075118c0 |
| H9 | fresh (round 4) | 4 | residual | Decisions 1, 3, 5 | Mechanics in the decision. | ADR lines 59, 77-78, 86 | open | 075118c0 |
| F13 | fresh (round 2) | 4 | residual | Consequences "Shipping code no longer edits the pricing model" | Not qualified as Decision 1 was. | ADR `:95` | open | 075118c0 |
| F14 | fresh (round 2) | 4 | residual | Design §2 "opens a membership" | Opening needs the `run:<slug>` resource from a successful load of that file. | `lib/Registry/DAO.pm:131-153` | open | 075118c0 |
| G10 | fresh (round 3) | 4 | residual | Decision 1; Goal 1 "an offer tenants hold" | Same matter as C25. | `registry-run-right-at-import.sql:54-57` | open | 075118c0 |
| N10 | direction | 5 | none (a check on the round's fix) | Decision 1 "(import and Workflow Builder)" | None: the two named paths are every production inserter. | `grep` over `lib`, `sql/deploy` | not a finding | 075118c0 |
| N11 | direction | 5 | residual (for ADR 010's assessment) | Decision 3 exception as ADR 010 uses it ("in place") | "In place" must mean new tables; a refused conversion stops the deploy. | `010-...md:60-68`; `priceops-model.md:92-95` | open | 075118c0 |
| H10 | fresh (round 4) | 5 | residual | Design §2 "the trigger goes"; Constraints (overlap) | Old release's Builder creates a registry workflow with no right during overlap. | `CreateWorkflow.pm:52-58`; `migrations-expand-only.t:22,44` | open | 075118c0 |
| J1 | fresh (round 5) | 5 | residual | Design §2 "the same DAO path"; Decision 1 | Same as C21: the path refuses every shipped workflow on a fresh deploy; plan silent. | `Workflow.pm:203-204`; `solo-grants-workflow-set.sql:83-86` | open | 075118c0 |
| J2 | fresh (round 5) | 5 | residual | Decision 3, 4; design §3 | Same matter as F3: retire = delete migration for v6 slugs; say when the list drops. | `Tenant.pm:1255-1257` | open | 075118c0 |
| J3 | fresh (round 5) | 5 | residual | Decision 1 "a complete, error-free import" | Same matter as G5. | `lib/Registry.pm:1202-1209` | open | 075118c0 |
| J4 | fresh (round 5) | 5 | residual | Decision 1 "not by the SQL trigger" | Same matter as H10; drop it one PR later. | `CreateWorkflow.pm:52-58`; `CONTRIBUTING.md:280-296` | open | 075118c0 |
| J5 | fresh (round 5) | 5 | residual | Decision 1 fixed bundles vs delete trigger | Same matter as A11/F8. | ADR lines 58-69 | open | 075118c0 |
| J6 | fresh (round 5) | 5 | residual | Decision 2 | Same matter as F5. | `workflow-run-entitlements.sql:87-116` | open | 075118c0 |
| J7 | fresh (round 5) | 5 | residual | Design §1 `resource-bundles`, §5 `platform-terms-change` | Both are shipped files and join the bundle unless `never_copied`. | `WorkflowDivergence.pm:17-20` | open | 075118c0 |
| J8 | fresh (round 5) | 5 | residual | Decisions 1, 3, 5 | Mechanics in the decision. | ADR lines 58-66, 77, 86-88 | open | 075118c0 |

Notes on ids. The direction lens used D in round 1 and N from round 2. The round-2 fresh reader kept F when resumed; the round-3 fresh reader kept G; the round-4 fresh reader kept H. "Same matter as" in the consequence column means the raiser's row describes a defect another row also describes; each is kept as its raiser wrote it.

## Per-round record

Revisions and growth guard (an edit between rounds answers a held blocking finding; a residual never adds to the subject):

| round | revision read | revision after the round | diff of the subject | blocking held at the end of the round | what the author's response claims to answer | guard |
|---|---|---|---|---|---|---|
| 1 | `78c04052` | `3c0e1852` | ADR +17 / -6, design +28 / -20; ADR 004 +2 (back-link) | C1-C4, A1-A4, D1-D4 | A1, C4; A2, C2, D2; A3, C1; A4, D3; C3; D1; D4. The Consequences `grants_sql` line reworded as following from A2. | holds: each hunk answers a held finding |
| 2 | `3c0e1852` | `d946c8b7` | +22 / -7 | C7, C16, C17, A10, F1 | C7; A10, C16; C17; F1 (registry's run rights brought into scope) | holds; the F1 answer adds scope to answer a blocker, which N7 records |
| 3 | `d946c8b7` | `5c4eae13` | +11 / -7 | N5, G1 | N5; G1 | holds |
| 4 | `5c4eae13` | `075118c0` | +6 / -4 | H1 | H1 | holds |
| 5 | `075118c0` | none | n/a | none | n/a | n/a |

The response to round 1 also records that ADR 010 and its design changed (Solo v8 removed) to answer D1; those files are not this session's subject. The response to round 2 says Goal 1 and the Consequences are "then true as written"; the direction lens disputed that in round 3 (N5) and the author revised them.

Counts by round:

| round | blocking raised | residual raised | released in the round | blocking held at the end | outcome |
|---|---|---|---|---|---|
| 1 | 12 (C1-C4, A1-A4, D1-D4) | 22 | 0 | 12 | another round owed |
| 2 | 4 (C16, C17, A10, F1); C7 promoted | 19 | 15 (the 12 round-1 blocking; C5, A6, A7) | 5 | another round owed |
| 3 | 2 (N5, G1) | 18 | 10 (C7, C16, C17, A10, F1; C13, A14, N1, N2, F2) | 2 | another round owed |
| 4 | 1 (H1) | 16 | 6 (N5, G1; C23, A15, G3, F10) | 1 | another round owed |
| 5 | 0 | 10 (and N10, classed none) | 4 (H1; G2, F11, N3) | 0 | converged |

Totals: 104 findings; 20 blocking, all released; 35 released in all; 69 residual open.

Recommendations by participant and round (M modify, A accept, a dash where the participant did not sit):

| participant | 1 | 2 | 3 | 4 | 5 |
|---|---|---|---|---|---|
| codebase | M | M | A | A | A |
| architecture | M | M | A | A | A |
| direction | M | M | M | A | A |
| round-2 fresh reader (F) | - | M | A | A | A |
| round-3 fresh reader (G) | - | - | M | A | A |
| round-4 fresh reader (H) | - | - | - | M | A |
| round-5 fresh reader (J) | - | - | - | - | A |

What each round turned on, as the reports state it:

- **Round 1** (`78c04052`). All three lenses recommended modify. The blocking findings: pricing tables said to be excluded from `clone_schema` (C1, A3); a Perl `grants_sql` said to replace joins in database functions (C2, A2, D2); the bundle said to start empty on a fresh deploy (C3); ADR 004 (a) contradicted and not named (C4, A1); operator-made bundles changing published grants (A4, D3); v7 called the last pricing migration while ADR 010 planned v8 (D1); a control claimed for the operator check that does not exist today (D4).
- **Round 2** (`3c0e1852`). All twelve released. The codebase lens promoted its own C7 ("the import's transaction"; closing from the files of a partial or failed import) and the direction lens held it too. New: members "never a metered resource" against the code (C16, A10); Goal 4 against §6 (C17); the fresh reader's F1, registry's per-workflow offers still published in SQL by a trigger.
- **Round 3** (`d946c8b7`). All five released. The direction lens raised N5 (the F1 fix made "publishes no version" false as worded). The fresh reader raised G1 (members opened by rows, closed by files).
- **Round 4** (`5c4eae13`). N5 and G1 released. The fresh reader raised H1 (the trigger fires on every insert, not only at import; Workflow Builder on the registry tenant relied on it). The codebase lens corrected one of its own round-3 checks, which made G5 a real edge; it and four others kept G5 residual.
- **Round 5** (`075118c0`). H1 released. Seven participants, seven accepts, no blocking finding.

What participants declared they did not examine, consolidated: GitHub issue #579 (its summary in the decision was taken as given); ADR 010 as a decision in its own right; the plan beyond greps; no run of two releases side by side (C6, G5, H4 and related rows are from reading the code and the entrypoint); how Render sequences instances; the Stripe side of a move beyond the sweep headers (D9); the `platform-terms-change` screens against the design system; tenant-schema copies of the grants function under `search_path`; production data (whether a priced or linked v6 holder exists). Tests run: `t/priceops/solo-lists-every-shipped-workflow.t` (codebase lens round 1; round-4 fresh reader); scratch probes `codebase/probe-clone.t`, `codebase/probe-own-right.t`, `codebase/probe-v6-vs-files.t`, `fresh2/ship.t`. No participant ran the full suite.

## Residuals carried to refinement

All 69 open residual rows, grouped by subject. An id appears once. The drafter ranks nothing; where participants said what comes first, that is recorded as theirs.

### What participants put first

- **The plan must be regenerated** from the accepted decision before anyone executes it (A13, N7; every lens and the F reader say so; the author's response to round 2 says it will be). It still says `grants_sql`, "excluded from `clone_schema`", and tests the table is not cloned.
- **F4**, a Solo price above $0 leaves signup with no offer. Architecture (rounds 3 to 5): "the residual I would put first". Direction (rounds 4 and 5): item 1 of what the plan must carry. Codebase (round 5): "still the residual I would list first". All ask for a named plan task: the publish step refuses it.
- **G5 (with J3)**, an older release's complete import closing newly shipped memberships. Round-4 fresh reader (round 5): "the first thing the plan must not lose". Codebase, G and F: a named plan task with a test. The codebase lens offers one design sentence if the session wants it there: "a release that is not the latest to have imported closes nothing."
- **J1 (with C21, A16, N6, F12, H7)**, the tenants' run-right DAO path refuses an existing `run:` resource, which exists for every v6 slug before import. Direction lists it second.

### A. Registry's run rights through the DAO

- Idempotent form of the path (reuse the resource, skip a held right, do not revive an ended one); whether registry's own runs carry a `workflow_runs` meter is unruled: C21, A16, N6, F12, H7, J1
- Opening a membership follows a successful load of that file: F14
- Tests that create registry workflows directly need the grant from a helper: C22
- Do not drop the trigger in the release that stops relying on it (old release's Builder during overlap): H10, J4

### B. Deploy overlap and import as evidence

- An older release's full import closes memberships shipped since: G5, J3
- The old worker's sweep disables workflows first shipped in the v7 release until it stops: C6, G6, H4

### C. v6's explicit list on v7

The list is permanent and copied forward, so for v6-era slugs a retirement that is not a row delete revokes nothing; say retire means a delete migration for these, and when the list is dropped (ADR 010's re-expression is named as a place). Check v6's set against `workflows/` in the v7 change (equal today, per the codebase lens's probe).

- C9, A8, D8, F3, G4, H3, J2, N9

### D. The delete trigger and fixed bundles

- Scope the trigger to the shipped bundle and to `registry` (tenant clones; a `replace` ruling): C8, A11, F8, J5
- "Never by `registry.workflows` rows" beside the delete trigger; a delete-and-rebuild migration of a still-shipped workflow: C24, A17, N8, H2
- What enforces "fixed", and how the shipped bundle is identified: C20, N4

### E. Invariants and the grants function

- `entitlement_one_run_right` fires only on entitlement writes; a membership opening can give a second right: F5, G7, H6, J6
- The grants function's schema under `sync_tenant_code`: C18

### F. The v7 guard's wording

- "Compares every column" and "grants equal v6's" cannot pass word for word: F7, G8, H5

### G. `offer-publishing`, `resource-bundles` and the accept move

- Test helper "is deleted" (86 files use it): C10
- "The platform-offer guard keeps tenants away" misdescribes the guard: C11, H8
- Copy-forward of allowances is new work in the step: C12
- Copying on a move under a `replace` ruling with runs: F6
- Stripe timing, version pinning, signup crossing a publish: D9
- "Ended by move" is not a model state: A9
- No tool path lets a later version name a different bundle: G9
- Whether `resource-bundles` and `platform-terms-change` join the shipped bundle: J7

### H. Rulings and other decisions

- A change that is neither a workflow list nor a price needs perigrin's ruling before ADR 010: D6
- No sunset path for old versions: D7
- The re-expression exception under the immutability triggers, and "in place" in ADR 010: C19, N11 (N11's raiser places it in ADR 010's assessment)
- Name ADR 004's settled question; update its "(proposed)" note at acceptance: A12

### I. Mechanics in the decision

- C14, A5, D5, F9, H9, J8

### J. Wording

- C15 (v1 to v2 moved nobody); D10 and F13 ("Pillar 5 holds", "Shipping code no longer edits the pricing model"); G10 and C25 ("an offer tenants hold", when registry is a tenant)

## Record

The participants' reports for each round, the briefs, the author's four responses and the probes are in the session's scratch directory and are not part of the repository. This minute carries the ledger in full and the record of each round; participants are quoted only where a statement is attributed to them.
