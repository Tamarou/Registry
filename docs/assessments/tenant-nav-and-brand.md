# ABOUTME: Minute of the crochet:assess session on the implementation plan for ADR 008 (tenant-driven navigation and brand), held 2026-12-15.
# ABOUTME: Records the recommendation, the three axes, each round, the full findings ledger, and the residuals carried to refinement.

# Assessment minute: the plan for ADR 008, Tenant-Driven Navigation and Brand

**Recommendation: accept**

| | |
|---|---|
| Subject | `docs/superpowers/plans/2026-12-14-tenant-driven-navigation-and-brand.md` (an implementation plan of seven PRs) |
| Revision assessed | `dc2007d` (round 1 read `81b182e`; round 2 read `22a9fca`; round 3 read `dc2007d`) |
| Session date | 2026-12-15 |
| Outcome | Converged in round 3 of the bound of 8. No blocking finding is held, none was raised in round 3 (the fresh reader included), none was promoted. Every participant recommends accept. |
| Findings | 87 recorded. 14 blocking, all released by their raisers. 73 residual: 71 open and carried to refinement; 2 (C11, D7) that their raisers say the edit for A4 answers. No raiser used the word "released" of a residual. |
| Security issue | The plan's PR 2 says "Fixes #566" (https://github.com/Tamarou/Registry/issues/566). Residual D12 records that the issue ends with a question for perigrin that the plan does not cover. |

The recommendation is the participants'. This minute was written by the session's drafter, who held no view on the subject, raised no finding, judged none and changed no classification. Every statement of evidence below is taken from a participant's report and is attributed to it. Classes are as each raiser declared them, and only a raiser released its own finding.

This session is a restart. An earlier assessment of an older version of this plan was suspended at its round 2; its ledger is `/tmp/claude-0/s/494870527158/scratchpad/assess/ledger.md`, in the session's scratch directory. After ADR 008 was accepted and then amended, the plan was rewritten twice, and this session began again from round 1. None of that ledger's findings is carried into this minute. The round-1 brief told participants they could check whether any of its blocking findings still applied and, if one did, to raise it as their own with fresh evidence. The codebase lens reports: "None of the suspended plan's blocking findings recurs unchanged."

## Who sat

All participants ran on fable.

| role | participant | ids | rounds |
|---|---|---|---|
| lens | codebase | C, CN | 1 to 3 |
| lens | architecture | A, AN | 1 to 3 |
| lens | direction | D, DN | 1 to 3 |
| fresh reader | round-2 reader | F, FN | fresh in 2; resumed in 3 |
| fresh reader | round-3 reader | G | fresh in 3 |
| author | revised the plan after rounds 1 and 2 and wrote a response to each | | |
| drafter | wrote this minute | | |

Each fresh reader states that it read the plan without the ledger, earlier reports or the author's responses. Round 1 had no fresh reader; the three lenses all read for the first time.

## The three axes

The brief's question: "Does this plan, followed literally, deliver ADR 008 (as amended) correctly, with `main` green after each PR?"

### 1. Codebase: does the plan agree with the code as it stands?

Answer as the participants left it: aligned, with misses recorded as residuals.

- Codebase lens, round 3: "the plan now matches the two guard groups on the platform routes, and all six of my round-1 mismatches stay fixed."
- Codebase lens, round 1, on what it verified true before any edit: `Workflows#index` chooses the landing path by template file and `landing_data` receives `($db, params)` only; there are exactly three `201 DONE` sites (`Workflows.pm:342, 461, 726`) and `submit_form` accepts 302 or 201; `workflow_steps.metadata` exists and `copy_workflow` copies it; Solo holders already hold `admin-dashboard`, `tenant-storefront`, `user-creation`, `offer-publishing`, `in-studio-day-view` and the family-menu workflows (its probe 1), "so no Solo version is needed for the tenant homes"; task cross-references are consistent after renumbering.
- Round-3 fresh reader: "The plan's claims about the code held where I checked them", with a list of nine, ending "Every file and test the plan names exists." And: "The misses are G1-G3, G5 and G7: unstated test rewrites, one swapped label, one wrong source for a function body."
- Round-2 fresh reader, round 3: "the plan now matches the platform routes' two authorities, and the other claims I checked in round 2 still hold."
- Architecture lens, round 3: "the round-3 edit now matches the two guard groups in `lib/Registry.pm` and the security test that pins them; one sentence overstates (\"unchanged\", AN5)."
- Direction lens, round 3: "the edited step now matches the two `under` groups in `lib/Registry.pm:1306-1317` and the pinned test's outcomes; one sentence overstates that the test file is untouched (DN4)."
- How this was reached: thirteen round-1 blocking findings and one round-2 blocking finding were places where the plan stated or assumed something the code does not do (where the #566 check runs; what the parent dashboard and `/waitlist/status` render; the class of `user-creation`'s first step; two tests that enumerate `workflows/`; YAML step metadata; an authority check in commands; which guard each platform route sits under).

### 2. Architecture: does the plan agree with the decisions in force and the project's rules?

Answer as the participants left it: aligned.

- Architecture lens, round 3: "decision 3 is carried out by a check in the shipped template that the tenant's row cannot supply, with each page keeping the authority its route has today; no slug gains meaning, no Solo version is published, migrations only expand, and the 100% rule can hold in each PR."
- Round-3 fresh reader: "No conflict found with the ADRs or CLAUDE.md." Its list: SQL stays in the DAO; migrations only add; every changed stored row ships with a data migration and a data-checking verify; "The #566 fix follows decision 3: the authority check sits on the shipped template, which a tenant cannot author"; "ADR 004(b) holds: no new decision is made by matching slugs against registry."
- Round-2 fresh reader, round 3: "it keeps \"platform admin\" and \"holds operator\" as separate questions, as the operator-right design and its test require, and stays within ADR 008 as amended, ADR 004 and CLAUDE.md's rules."
- Direction lens, round 3: "in line with ADR 008 as amended and with the operator right as a holding rather than an identity; the open points are the throw-and-catch mechanism and the deploy-window ordering, both residual and both caught or bounded."
- Codebase lens, round 3: "the page-level predicate for each platform template now equals its route's predicate, which is what the spec asks."
- Open on this axis (residual): the step class written into stored rows before the release that ships it is serving (CN3, AN2, F8), which the architecture lens calls "the one nearest the line"; the template declaration is the primary control and neither the spec nor ADR 008 names it (AN4); `requires_holding` has no note in ADR 004 (A6); ADR 006's cross-tenant test is not named for four new places that run SQL (A14).

### 3. Direction: does the plan deliver what the owner ruled, and is it the right move?

Answer as the participants left it: aligned.

- Direction lens, round 3: "the plan delivers the rulings, the seven-PR order is right, and no PR as written removes a page a persona depends on."
- Round-3 fresh reader: "The plan delivers each ADR 008 decision as amended: homes on held workflows, plain-link menus filtered by the run gate, the way back, brand by host, one shell, teacher as staff, students on the family home, and no Solo version. The two readings the plan flags for perigrin are flagged honestly. G14 is the one consequence of the amendment worth saying aloud before PR 3."
- Round-2 fresh reader, round 3: "it delivers the rulings and can be carried out as written; what remains are residuals that a test in the same task catches or that the ledger can answer."
- Architecture lens, round 3: "unchanged; the plan carries the owner's rulings, and the edit restores the platform-admin and operator distinction the code already makes."
- Codebase lens, round 3: "no change this round beyond keeping the fleet pages independent of the operator holding, as the pinned test intends."
- No participant challenged an owner ruling. Architecture, round 1: "I do not challenge any ruling."
- Open on this axis (residual), as the direction lens lists them in round 3: "Alex's home lists only platform pages (D5, DN5), default menus are unpinned until PR 7 (D8), and #566's tenant-level question needs its own issue before the close (D12)." Points participants mark as for perigrin: C18 (staff lose "my classes" and the week ahead), D11 (what a student can do with their own booking), G13 (the scope of the no-"studio" copy rule).

## The rounds

Revisions and the growth of the subject:

| round | revision read | revision made after the round | diff of the subject | what the author said the edit answered |
|---|---|---|---|---|
| 1 | `81b182e` | `22a9fca` | +11 / -10 lines; 478 lines to 479 | A1, C1; A2, C5; A3, C4, D1; A4; C2, D2; C3, D3; C6. "No residual was answered in the subject." |
| 2 | `22a9fca` | `dc2007d` | +2 / -2 lines; 479 lines | F1. "No residual answered in the subject." |
| 3 | `dc2007d` | none | n/a | n/a |

Across both revisions the plan changed by +12 / -11 lines in one file (architecture, round 3). Each hunk of the two diffs falls in a task step that the author's responses tie to a blocking finding; the hunks are listed under each round below.

Counts by round:

| round | blocking raised | residual raised | blocking released in the round | blocking held at the end | outcome |
|---|---|---|---|---|---|
| 1 | 13 (C1 to C6, A1 to A4, D1 to D3) | 32 | 0 | 13 | another round owed |
| 2 | 1 (F1) | 18 | 13 (all of round 1's) | 1 | another round owed |
| 3 | 0 | 23 | 1 (F1) | 0 | converged |

Totals: 87 rows; 14 blocking, all released; 73 residual. No residual was promoted in any round; each resumed participant states "none promoted" in rounds 2 and 3. No blocking finding was demoted.

Recommendations by participant and round (M modify, A accept, a dash where the participant did not sit):

| participant | 1 | 2 | 3 |
|---|---|---|---|
| codebase | M | A | A |
| architecture | M | A | A |
| direction | M | A | A |
| round-2 fresh reader | - | M | A |
| round-3 fresh reader | - | - | A |

### Round 1 (`81b182e`)

The three lenses each recommended modify. Codebase: "The direction survives the code; six steps do not work as written." Architecture: "The direction is sound and matches the owner's rulings; the blocking findings are places where the plan, followed literally, does not deliver decision 3 or cannot leave `main` green." Direction: "All three are local repairs, none needs a new ruling."

The thirteen blocking findings describe seven defects:

- **The #566 check can be skipped (C1, A1).** The plan put the authority check in the shipped step class's `landing_data`; the page is chosen by slug and the class by the tenant's own row. Codebase probe 1, the #566 probe with the first step's class set to `Registry::DAO::WorkflowStep`: `BEFORE tenant-signup: 403`, `AFTER (base-class first step): 200`. Architecture's probe `A/probe_class.pl` gave the same. The plan's test used the class that carries the check, "so it goes green while #566 stays reproducible by changing one string" (C1).
- **New platform YAML files turn two tests red (C5, A2).** Six new platform-only workflows ship with no run right in Solo; `t/priceops/solo-lists-every-shipped-workflow.t` and `t/dao/workflow-divergence.t` fail on any such slug not in `%NOT_COPIED`. Architecture ran the first test on a copy of the tree with one file added: `Result: FAIL`.
- **`user-creation`'s first step is the base class (C4, A3, D1).** It has no `landing_data`; giving the People page data needs a new class and a data migration over `registry` and every tenant copy, and the task listed none. "Tests green, production broken" (C4).
- **The family's bookings page is lost (C2, D2).** Bookings, pay links, Transfer, Drop and waitlist offers are rendered only by `parent_dashboard#index`, which the plan turned into a redirect; Task 6.2 then asserted on panels no task built.
- **`/waitlist/status` is both embedded and redirected (C3, D3).** One URL could not be an `hx-get` panel and a redirect to `/`; Step 5 asserted both.
- **YAML step metadata dies at import (C6).** Codebase probe 2: `from_yaml step metadata=1: DIED: Cannot bind a reference`.
- **A false claim about commands (A4, classed "blocking (one-line fix)").** "The command refuses to run without operator authority, as the existing operator commands do"; no command checks any authority. The codebase and direction lenses raised the same point as residual (C11, D7).

What the author changed (`22a9fca`), by hunk, with the findings its response names:

| plan step edited | findings answered |
|---|---|
| Task 2.4 Step 2: the test covers both `SignupPlace` and the base class | A1, C1 |
| Task 2.4 Step 4: authority declared by the shipped template (`% page_requires 'operator'` or `'platform_host'`), with the `landing_data` checks kept "as data protection" and a test that every platform or cross-tenant template declares it | A1, C1 |
| Task 3.4 Step 4: the tenant-authored row is tested "with any first-step class" | A1, C1 |
| Task 3.4 Step 5: the platform slugs and `platform-dashboard` added to `%NOT_COPIED`, naming both tests | A2, C5 |
| Task 3.1 Files and Step 2: `PeopleLanding`, the YAML change, a data migration with a data verify, and a test that seeds the old class first | A3, C4, D1 |
| Task 4.2 Step 1: the command "checks no authority itself: shell access to the deployment is the operator's authority" | A4 |
| Task 4.3 Step 3: a new fragment route `/parent/dashboard/bookings`; `/waitlist/status` "stays a route"; "Only `/parent/dashboard` redirects to `/`" | C2, D2; C3, D3 |
| Task 6.2 Steps 1 and 2: the student test asserts on the bookings panel and scopes its DAO calls | C2, D2 |
| Task 4.1 Step 1b (new): `from_yaml` and `to_yaml` carry step metadata, with a failing test first | C6 |

### Round 2 (`22a9fca`)

All thirteen round-1 blocking findings were released by their raisers. Codebase and architecture each probed the new mechanism and found it buildable: a helper that dies with an object, caught in `around_action`, answers 403 with none of the template's body. Architecture re-ran its Solo probe with the slug added to `%NOT_COPIED`: `All tests successful. Files=4, Tests=36`. All three lenses recommended accept.

The fresh reader recommended modify on one blocking finding:

- **F1.** The plan put every `platform-*` page behind the operator holding. Three of the five are platform-admin pages today (`/platform/tenants`, `/platform/runbook`, `/platform/settings` under `require_platform_admin`); only revenue and usage sit under `require_operator`, and `t/security/operator-right.t:57-76` pins the difference. The fresh reader ran that test: "PASS, 9 tests, today." Followed literally, "with the operator right revoked, Alex loses the fleet, runbook and settings pages, and the pinned test goes red or has its intent rewritten."

The same route evidence had been residual row C15 since round 1. Its raiser, in round 3: "Agree, and it corrects me ... I had the route evidence but missed that `t/security/operator-right.t:58-76` pins the difference."

Eighteen residuals were raised, ten by the lenses against the round-1 edits (CN1 to CN3, AN1 to AN4, DN1 to DN3) and eight by the fresh reader (F2 to F9).

What the author changed (`dc2007d`), by hunk:

| plan step edited | finding answered |
|---|---|
| Task 3.4 Step 1: only `platform-revenue` and `platform-usage` carry `requires_holding: operator`; tenants, runbook and settings "are platform-admin pages and carry none" | F1 |
| Task 3.4 Step 4: revenue and usage templates carry `page_requires 'operator'`, the other three `page_requires 'platform_admin'`; "With the operator right revoked, `t/security/operator-right.t` holds unchanged" | F1 |

### Round 3 (`dc2007d`)

F1 was released by its raiser, which re-ran `t/security/operator-right.t` ("PASS, 9 tests, as the baseline the edit now promises to keep"). The three lenses agreed that F1 had been blocking and that the edit answers it. The new fresh reader: "I found no finding that meets the blocking test. 15 residuals are recorded below; none holds the plan open." Five participants, five accepts.

Twenty-three residuals were raised. Eight are the resumed participants' on the round-2 edit, two matters each raised by all four: the sentence "`t/security/operator-right.t` holds unchanged" (CN4, AN5, DN4, FN1), and `platform-dashboard` still carrying the operator holding (CN5, AN6, DN5, FN2). The other fifteen are the fresh reader's (G1 to G15).

### What participants declared they did not examine

Consolidated from their reports.

- The plan's migrations, the full test suite and Playwright were not run by anyone (round-2 fresh reader, direction, round-3 report of the round-2 fresh reader).
- PRs 1, 5 and 7 were not re-examined after round 1 by the codebase or architecture lens, "no edit touched them".
- Direction, round 2: PR 1, PR 5 and "PR 7 beyond DN3" were not re-examined. Round 3: "PRs 1, 2 (beyond Task 2.4 Step 4), 5, 6 and 7", and the round-1 edits beyond confirming the round-3 diff left them untouched (corrected at the direction lens's confirmation).
- The direction lens ran no probe in any round; its evidence is code reading.
- Whether `page_requires` holds when a template is rendered from a database row through `Mojolicious::Plugin::DBTemplates` (codebase, round 2), and whether a thrown refusal survives that render path unwrapped (codebase, round 3). The probes used file templates in a bare Mojolicious::Lite app.
- The step-class deploy window was "not probed against an old checkout" (architecture).
- How step templates are resolved during a run; the architecture lens "took the plan's statement as given".
- Whether `can_run` for the three platform-admin pages survives `revoke_operator`, beyond reading that run rights and the operator holding are separate entitlements (round-2 fresh reader, round 3).
- Whether `entitlement-refund` and `entitlement-change` answer below 400 with no booking id "was not measured" (round-3 fresh reader, G12).
- The codebase lens did not run `t/security/operator-right.t` in round 3; it "relied on the fresh reader's recorded pass".
- Other participants' probes were read and not re-run (codebase, round-2 fresh reader).
- Direction, round 2: Task 2.5's effect on existing `hx-get` targets, the accent arithmetic, the test-helper claims and the Playwright specs.

## The ledger

All 87 rows. The session's working ledger holds each raiser's row in full (section, finding, evidence with file and line, probe output, consequence); this table gives each finding in brief. The working ledger has no status column, so each status here is taken from its raiser's round-2 and round-3 reports. "Open" means the row is a residual that its raiser did not release, and it is carried to refinement.

Notes on ids. C, A and D are the codebase, architecture and direction lenses' round-1 rows; CN, AN and DN their later rows. F is the round-2 fresh reader, FN its round-3 rows. G is the round-3 fresh reader. Plan line numbers in the working ledger are those of the revision the row was raised against. Probes were written in the session's scratch directory, which is not part of the repository.

| id | raiser | round | class | section of the plan | finding in brief | status |
|---|---|---|---|---|---|---|
| C1 | codebase | 1 | blocking | PR 2 Task 2.4 Steps 2-4; PR 3 Task 3.4 Step 4 | The authority check sits in the shipped class's `landing_data`, but the page is chosen by slug and the class by the tenant's row; a row with another first-step class skips the check and gets the page. "Fixes #566" is false. | released, round 2 |
| C2 | codebase | 1 | blocking | PR 4 Task 4.3 Step 3; PR 6 Task 6.2 | Bookings, past-due pay links, Transfer and Drop, and waitlist offers are rendered only by `parent_dashboard#index`, which becomes a redirect; the named panels do not carry them, and Task 6.2 tests content that does not exist. | released, round 2 |
| C3 | codebase | 1 | blocking | PR 4 Task 4.3 Steps 3 and 5; Task 3.3 | `/waitlist/status` is embedded by `hx-get` and redirected to `/` in one step; both Step 5 assertions cannot hold for one URL. | released, round 2 |
| C4 | codebase | 1 | blocking | PR 3 Task 3.1 (Files, Step 2) | `user-creation`'s first step is the base class with no `landing_data`; a new class needs a migration over existing rows, and the task lists none. Passes on a fresh database, empty or 500 in production. | released, round 2 |
| C5 | codebase | 1 | blocking | PR 3 Task 3.4 Steps 5-6; PR 4 Task 4.3 Step 1 | Six new platform-only YAML files with no Solo version fail two tests that enumerate `workflows/`; the plan names neither the tests nor `%NOT_COPIED`. | released, round 2 |
| C6 | codebase | 1 | blocking | PR 4 Task 4.3 Steps 1 and 4; PR 5 Task 5.6 Step 2 | Importing a YAML step with `metadata` dies today ("Cannot bind a reference"); a failed import refuses to start the app. | released, round 2 |
| C7 | codebase | 1 | residual | PR 4 Task 4.4 Step 2 (with 4.1, 2.3) | At sign-in `current_user` is not yet in the stash, so `home_for` sees an anonymous requester; admin and staff would land on `/`. The task's own test catches it. | open |
| C8 | codebase | 1 | residual | PR 1 Task 1.4 Step 3 | "Mount it before anything that reads or writes `$c->session`" cannot work: `before_dispatch` hooks read the session on every request before routing. | open |
| C9 | codebase | 1 | residual | PR 2 Task 2.2 Step 1 | The step cites `workflow-roles-data.sql` for `copy_workflow`'s body; the current body is `workflow-provenance.sql`'s, which adds `authored_by`. | open |
| C10 | codebase | 1 | residual | PR 2 Task 2.5 Step 1 | The two example pages are labelled the wrong way round, and `/admin/people` becomes a redirect in PR 3. | open |
| C11 | codebase | 1 | residual | PR 4 Task 4.2 Step 1 | "As the existing operator commands do": no existing command checks any authority. The same point as A4. | raiser says, round 2, the edit for A4 "answers it and matches the code" |
| C12 | codebase | 1 | residual | PR 5 Task 5.6 Step 1 | Only `attendance-check` answers 500 today; `entitlement-stripe-move` answers 200 and creates a run. Wording. | open |
| C13 | codebase | 1 | residual | PR 3 Task 3.2 | An `offer-publishing/index` template flips `GET /offer-publishing` from auto-run to landing; the step expects existing tests to pass without saying they must change. | open |
| C14 | codebase | 1 | residual | PR 3 Task 3.4 Steps 2-3; PR 5 Task 5.5 Step 2 | POST error paths render the moved templates by name; PR 5's batch list still names template directories whose pages became redirects. | open |
| C15 | codebase | 1 | residual | PR 3 Task 3.4 Step 1 | Three of the five platform pages are not operator pages today. The matter F1 later raised as blocking. | open; not released by its raiser, who records in round 3 that F1 "corrects me" and that the edit answers F1 |
| C16 | codebase | 1 | residual | PR 1 Task 1.2 Step 1 | Contrast rule 2 is implied by rule 1, so "a mid-tone that fails rule 2" cannot be written as a test case. | open |
| C17 | codebase | 1 | residual | PR 2 Task 2.4 Steps 1 and 5 | A third shipped `<slug>/index` exists (`parent_dashboard`); the fetch test cannot see a template that reads across tenants through a helper. | open |
| C18 | codebase | 1 | residual | PR 4 Task 4.3 Step 2 | The teacher page shows the teacher's own events for a week; the admin panel lists every event for one date. Staff lose "my classes". "A direction question more than a code one." | open |
| A1 | architecture | 1 | blocking | PR 2 Task 2.4 Steps 2-4 and 6; PR 3 Task 3.4 Steps 1 and 4; Goal | The check is in a class the tenant's row chooses; ADR 008 decision 3 asks for "a check no tenant row can supply", and "this check is one the tenant row declines to call". | released, round 2 |
| A2 | architecture | 1 | blocking | PR 3 Task 3.4 Steps 1, 5, 6; PR 4 Task 4.3 Step 1; Architecture | Six new YAML files ship with no run right in Solo; `solo-lists-every-shipped-workflow.t` fails. PRs 3 and 4 cannot leave `main` green. | released, round 2 |
| A3 | architecture | 1 | blocking | PR 3 Task 3.1 (Files; Step 2) | "The first step of `user-creation`" is the base class; the task lists no YAML file, no migration of `workflow_steps.class`, and no verify on the data. | released, round 2 |
| A4 | architecture | 1 | blocking (one-line fix) | PR 4 Task 4.2 Step 1 | A false claim: no command checks any authority; a CLI has no requester. | released, round 2 |
| A5 | architecture | 1 | residual | PR 2 Task 2.4 Steps 2 and 4 | `tenant-signup` is public on the platform host; no Task 2.1 predicate separates that visitor from a tenant admin. The predicate must be about the request tenant and is not named. | open; raiser says AN3 "narrows" it "but does not close" it |
| A6 | architecture | 1 | residual | PR 2 Tasks 2.2, 2.3 | `requires_holding` is a second rule in the run gate; ADR 004 carries no note (carried from the ADR minute, AR4). | open |
| A7 | architecture | 1 | residual | Global Constraints | `no-sql-outside-dao.t` scans `lib/**/*.pm` only; the new fetch test does not cover layouts and partials, where the menu code goes. | open |
| A8 | architecture | 1 | residual | PR 1 Task 1.6 Step 4 against Global Constraints | The verify fails while any row says "studio"; the Global Constraint says skip copies that differ. A skipped copy can stop a deploy. | open |
| A9 | architecture | 1 | residual | PR 3 Tasks 3.1, 3.2; PR 4 Task 4.3 | As landing pages, People and Payments sit behind `can_run`; a lapsed tenant loses them, and with `admin-dashboard` lapsed has no home. No test for what that tenant sees. | open |
| A10 | architecture | 1 | residual | PR 4 Task 4.3 Steps 2-4, Task 4.4 Step 2 | A copy whose metadata differs is skipped and verify checks only unskipped schemas; once `%HOME` is deleted that tenant has no home, and nothing lists the skipped schemas. | open |
| A11 | architecture | 1 | residual | PR 4 Task 4.3 Steps 2 and 5 | The Settings panel is admin-only but `/admin/connections` admits staff today. | open |
| A12 | architecture | 1 | residual | PR 4 Task 4.1 Step 2; Task 4.3 Step 2 | `home_url` "knows" the storefront is `/` without saying how; `/teacher/` redirects to a literal slug though a tenant's staff may have another home. | open |
| A13 | architecture | 1 | residual | PR 2 Task 2.3 Step 2 | "Renders on false" loses the gate's three distinct refusals; the menu calls `may_start_workflow` per entry on every page. | open |
| A14 | architecture | 1 | residual | PRs 1, 4, 6 (ADR 006) | `set_brand`, `homes_for_role`, `set_home` and the student case in `Message.pm` have no cross-tenant test named. | open |
| A15 | architecture | 1 | residual | PR 5 Task 5.1 Step 2; Global Constraints; Playwright command | "Add an overflow-wrap class" is a utility class of the kind forbidden; Playwright runs chromium only where CI runs firefox too; the spec says two `201 DONE` sites and the plan's three is correct. | open |
| D1 | direction | 1 | blocking | PR 3 Task 3.1 Step 2 | The people list is to come from a `landing_data` the base-class first step does not have; no data migration is listed; the criterion passes on a fresh database before the work exists in any deployed schema. | released, round 2 |
| D2 | direction | 1 | blocking | PR 4 Task 4.3 Step 3; PR 3 Task 3.3; PR 6 Task 6.2 | The parent dashboard's main content is rendered only by `parent_dashboard#index`, which redirects; no task moves it. "That removes the family persona's core page". | released, round 2 |
| D3 | direction | 1 | blocking | PR 4 Task 4.3 Steps 3 and 5 | Waitlist status is embedded with `hx-get` and its only route redirects to `/`; "one route cannot do both". | released, round 2 |
| D4 | direction | 1 | residual | PR 4 Task 4.3 (and Task 5.0's scope) | A tenant holding an edited copy of either home template gets the redirects without the panels; PR 5 has a pre-check for edited copies and PR 4 has none. | open |
| D5 | direction | 1 | residual | PR 4 Task 4.3 Step 1 | `platform-dashboard`'s menu is only the `platform-*` slugs, so the platform's own tenant-admin pages are unreachable from Alex's navigation except by typed URL. | open |
| D6 | direction | 1 | residual | PR 2 Task 2.4 Steps 2 and 4 | The #566 test is on `tenant-signup`, and no person predicate separates the platform's visitor from a tenant admin; the rule is not named. | open; raiser says, round 2, "partly answered by the edit" (see DN2) |
| D7 | direction | 1 | residual | PR 4 Task 4.2 Step 1 | No existing command has an operator-authority check. The same point as A4. | raiser says, round 2, "D7 is answered" |
| D8 | direction | 1 | residual | PR 4 Task 4.3 Steps 2-3, 5 | The default menus are not listed; Step 5's test is relative to the metadata, so an empty menu passes. Nothing pins reachability until PR 7. | open |
| D9 | direction | 1 | residual | PR 4 Task 4.3 Step 3 | On the platform host `/` serves `registry-storefront`, but the migration puts the family home metadata on `tenant-storefront` in `registry` too. | open |
| D10 | direction | 1 | residual | PR 4 Task 4.3 Step 5; PR 5 Task 5.7 Step 2; PR 7 Task 7.2 Step 3 | "Every menu link answers below 400" by GET starts a run and a metering event for each task workflow, after every signed-in test. | open |
| D11 | direction | 1 | residual | PR 6 Task 6.2 | The family menu's refund and change workflows do not admit `student`; a student sees their booking and can do nothing with it. Possibly intended; state it. | open |
| D12 | direction | 1 | residual | PR 2 Task 2.4 Step 6 ("Fixes #566") | #566 ends with an open question for perigrin about ungranted tenant-level slugs; closing the issue buries it, and PR 3 adds two more landing pages to that surface. | open |
| CN1 | codebase | 2 | residual | PR 2 Task 2.4 Step 4 | A helper that calls `render` from inside a template produces no response; it has to throw and be caught outside. Probe 3: render-and-return gives an empty body; die-and-catch gives 403. | open |
| CN2 | codebase | 2 | residual | PR 4 Task 4.3 Files line; Task 3.3 | The Files line still lists a redirect for `/waitlist/status`; Step 3 says only `/parent/dashboard` redirects. Leftover wording. | open |
| CN3 | codebase | 2 | residual | PR 3 Task 3.1 Step 2 | The migration writes `PeopleLanding` into stored rows before the release that ships the class is serving; the old release refuses a class it does not ship. | open |
| AN1 | architecture | 2 | residual | PR 2 Task 2.4 Step 4 | A helper that renders from inside a template does not stop the page; it must throw. Say "throws a typed refusal, caught where `NotIncluded` is". | open |
| AN2 | architecture | 2 | residual | PR 3 Task 3.1 Step 2; PR 2 Task 2.4 Step 4 | `PeopleLanding` is written into every tenant's row in the release that first ships the class; ADR 002's load check refuses it on the release still serving. The same for a template row calling `page_requires` before the helper exists. | open |
| AN3 | architecture | 2 | residual | PR 2 Task 2.4 Step 4 | The declaration test reads files, and a database row shadows the file; `'platform_host'` is new and undefined. | open |
| AN4 | architecture | 2 | residual | PR 2 Task 2.4 Step 4 against the spec and ADR 008 decision 3 | The template declaration is now the primary control and neither the spec nor ADR 008 names it. | open |
| DN1 | direction | 2 | residual | PR 4 Task 4.3 Files line | The Files line still lists a redirect for `/waitlist/status`. "One-word fix." | open |
| DN2 | direction | 2 | residual | PR 2 Task 2.4 Step 4 | (a) `'platform_host'` is undefined; (b) render-and-stop from inside a template is a render within a render; (c) `landing_data` runs before the template check; and the audit's marks live only in the PR description. | open |
| DN3 | direction | 2 | residual | PR 7 Task 7.1 Step 2 | `/waitlist/status` is now a full-page route reached only by `hx-get`; the coverage fixture does not say whether it is a gap or an exclusion. | open |
| F1 | fresh (round 2) | 2 | blocking | PR 3 Task 3.4 Steps 1, 4, 6 (and Task 2.4 Step 4) | Every `platform-*` page is put behind the operator holding; three are platform-admin pages today and `t/security/operator-right.t` pins the difference. Step 1 contradicts itself and the spec. | released, round 3 |
| F2 | fresh (round 2) | 2 | residual | PR 2 Task 2.4 Step 4 | `page_requires` cannot render from inside the template; throw-and-catch or stash-plus-`after_render` work. | open |
| F3 | fresh (round 2) | 2 | residual | PR 4 Task 4.3 Files line and Step 3; PR 3 Task 3.3 | `/waitlist/status` listed for a redirect in the Files line and Task 3.3, against Step 3's "Only". "I stand aside." | open |
| F4 | fresh (round 2) | 2 | residual | PR 2 Task 2.5 Step 1 | The test's labels are swapped (`/admin/people` uses `% layout`; `/user-creation` uses `extends`). | open |
| F5 | fresh (round 2) | 2 | residual | PR 3 Task 3.2 Step 3; PR 4 Task 4.3 | Two changes break existing tests and the task says "run", not "update". | open |
| F6 | fresh (round 2) | 2 | residual | PR 3 Task 3.4 Step 2 | The usage-limit POST re-renders `platform/usage` on error, the template being moved. | open |
| F7 | fresh (round 2) | 2 | residual | PR 1 Task 1.4 Step 3 | The logo route cannot avoid the session by route order; the plan's alternative (mark it so the hook skips it) is the one that works. | open |
| F8 | fresh (round 2) | 2 | residual | PR 3 Task 3.1 Step 2 | The migration names a class the release still serving does not have; `user-creation` fails for that release during the deploy window. | open |
| F9 | fresh (round 2) | 2 | residual | context (spec); PR 4 Task 4.4 | The spec says two `201 DONE` sites; there are three, as the plan says. | open |
| CN4 | codebase | 3 | residual | PR 3 Task 3.4 Step 4 against Step 3 | "`operator-right.t` holds unchanged" cannot be literally true: Step 3 turns two paths the test asserts 200 on into redirects. "Only the word \"unchanged\" is wrong." | open |
| CN5 | codebase | 3 | residual | PR 4 Task 4.3 Step 1 | `platform-dashboard` still carries `requires_holding: operator`; with the right revoked Alex's home falls back to `admin-dashboard`, whose menu lists no platform page. | open |
| AN5 | architecture | 3 | residual | PR 3 Task 3.4 Step 4 against Steps 3 and 6 | "Holds unchanged" cannot be literally true; the test's requests must move to the new paths. "\"its intent holds\" is the accurate wording." | open |
| AN6 | architecture | 3 | residual | PR 4 Task 4.3 Step 1 | With the operator right gone, the three platform-admin pages stay served and no menu reaches them. "Matches the spec, so not a contradiction." | open |
| DN4 | direction | 3 | residual | PR 3 Task 3.4 Step 4 against Steps 3 and 6 | Step 4's "unchanged" and Step 6's "follow the redirect or request the new path" disagree on whether the file changes. | open |
| DN5 | direction | 3 | residual | PR 4 Task 4.3 Step 1 | The home requires the holding while three pages on its menu do not. "The same shape as D5 seen from the other side." | open |
| FN1 | fresh (round 2, resumed) | 3 | residual | PR 3 Task 3.4 Step 4 against Steps 3 and 6 | "Holds unchanged" cannot be literal; the file also builds its own database without importing workflows, so the new paths need the `platform-*` rows there. "I stand aside." | open |
| FN2 | fresh (round 2, resumed) | 3 | residual | PR 4 Task 4.3 Step 1 | `platform-dashboard` is the only home whose menu lists the `platform-*` pages and still requires the holding. | open |
| G1 | fresh (round 3) | 3 | residual | PR 3 Task 3.2 Steps 2-3 | An `index` template moves `GET /offer-publishing` to the landing path; about 12 existing tests enter the run by that GET. Also: a visit no longer resumes the session's unfinished run. | open |
| G2 | fresh (round 3) | 3 | residual | PR 3 Task 3.1 Step 3; PR 4 Tasks 4.3-4.4 | Task 3.1 expects PASS before the old-route tests are updated; PR 4's redirects imply a sizeable test rewrite it does not name. | open |
| G3 | fresh (round 3) | 3 | residual | PR 3 Task 3.1 Step 2 | `People` actions flash a message and redirect to `admin_people`; once that route only redirects, the flash is consumed and never reaches `/user-creation`. | open |
| G4 | fresh (round 3) | 3 | residual | PR 4 Task 4.3 Files against Step 3 (and Task 3.3) | Internal contradiction on whether `/waitlist/status` redirects. Step 3's "Only" and Step 5 both prevent the wrong reading. | open |
| G5 | fresh (round 3) | 3 | residual | PR 2 Task 2.5 Step 1 | The two example pages are labelled the wrong way round. "A false statement about the code only." | open |
| G6 | fresh (round 3) | 3 | residual | PR 2 Task 2.4 Step 4 | `page_requires` "renders the refusal and stops" is achievable only by throwing; the plan does not say which. Probe `G/probe1.pl`. | open |
| G7 | fresh (round 3) | 3 | residual | PR 2 Task 2.2 Step 1 | "The same body" of `copy_workflow` is not the one in the file the step cites; the current one carries `authored_by`. | open |
| G8 | fresh (round 3) | 3 | residual | PR 2 Task 2.3 Step 2 | Today's gate has three distinct refusals; "renders on false" does not say the boolean must keep the reason. | open |
| G9 | fresh (round 3) | 3 | residual | PR 3 Task 3.4 Steps 1, 4 | "Keeps its route's authority" and "holds unchanged" are close but not exact: the new gate is narrower, and the test's three 200 assertions on old URLs become 302. | open |
| G10 | fresh (round 3) | 3 | residual | PR 3 Task 3.4 Steps 2-3 | Two POST routes that "stay" re-render the old templates on error; nothing says what a POST to a thin workflow does. | open |
| G11 | fresh (round 3) | 3 | residual | PR 4 Task 4.4 Step 2 | Replacing `201 DONE` with a 302 makes an HTMX form post swap the home's fragment into the form's target, unless `HX-Redirect` is sent. Not covered by a named test. | open |
| G12 | fresh (round 3) | 3 | residual | PR 4 Task 4.3 Step 3 | The family menu's example workflows start from a booking id that a bare `GET /<slug>` lacks. Not measured. | open |
| G13 | fresh (round 3) | 3 | residual | PR 1 Task 1.6 Step 4 | `no-studio-copy.t` forbids the word everywhere, and some copy uses "studio" for the artist's workplace. "Worth a word with perigrin". | open |
| G14 | fresh (round 3) | 3 | residual | PR 3 Tasks 3.1-3.2 | People and Payments become reachable only while the tenant's run right is live. "A consequence to know, not a defect." | open |
| G15 | fresh (round 3) | 3 | residual | PR 4 Task 4.3 Step 1; PR 5 Task 5.5 Step 5 | `platform-dashboard`'s template is not said to carry `page_requires`; Task 5.5 removes the layout files but not registry's stored rows for them. | open |

## Fresh readers, by round

Observation only; the drafter draws no conclusion from it.

| round | revision read | fresh reader | blocking raised | residual raised | where the blocking finding sat | released in |
|---|---|---|---|---|---|---|
| 2 | `22a9fca` | F ids | 1 | 8 | PR 3 Task 3.4 Steps 1, 4, 6 (F1) | round 3 |
| 3 | `dc2007d` | G ids | 0 | 15 | n/a | n/a |

- Blocking findings held at the end of each round, 1 to 3: 13, 1, 0.
- F1's matter had a residual row from round 1 (C15). F1 was raised against text that the round-1 edit had extended (`page_requires 'operator'` on each platform template) as well as against Step 1's original sentence.
- Class splits on one matter: the CLI authority claim (A4 blocking; C11 and D7 residual), and the platform pages' authority (C15 residual in round 1; F1 blocking in round 2). In each case the author revised.
- The round-2 fresh reader on the round-1 blocking findings, read without the ledger: "I found each of them already answered in the text."

## Carried to refinement

The 71 residuals still open at the end of round 3, grouped by matter. An id appears once, under the matter its row is mainly about. Grouping is by subject only; the drafter ranks nothing. Section A holds the matters that the participants themselves flagged as closest to blocking or that more than one participant raised; where a participant said how near a matter came, its words are quoted.

### A. Closest to blocking, or raised by more than one participant

**A1. `page_requires` has to throw (five raisers: CN1, AN1, DN2, F2, G6).** Task 2.4 Step 4 says the helper "renders the Task 2.1 refusal and stops". Four probes agree that a helper which renders from inside a template gives no response ("A response has already been rendered"), and that a helper which dies with an object caught in `around_action` gives 403. The pattern exists for `NotIncluded` at `lib/Registry.pm:906-916`. The round-2 fresh reader first recorded that "a die inside a template arrives wrapped in `Mojo::Exception`", and withdrew that claim at its confirmation after re-probing ("caught class: Refusal", "/b -> 403"): the object reaches `around_action` bare, as the codebase lens's probe found. The codebase lens says "the builder should check under Registry's `DBTemplates` renderer." Direction, round 3: "This is the mechanism of the #566 fix, so I weighed promoting it. I leave it residual: Task 2.4 Step 2's test (403 with both classes) fails until the mechanism works, so the criterion cannot pass before its work exists." DN2 also records that `landing_data` runs before the template check, "harmless only because the class check guards the fetch".

**A2. The `PeopleLanding` migration during a deploy (three raisers: CN3, AN2, F8).** The data migration writes `Registry::DAO::WorkflowSteps::PeopleLanding` into every tenant's `user-creation` step in the release that first ships the class. The release still serving refuses a class outside its shipped tree, so `/user-creation` errors for every tenant for the length of the deploy, "and stays so if the new release fails to boot" (AN2). AN2 extends it to a template row that calls `page_requires` before the helper exists. Architecture, round 3: "the one nearest the line: three participants raised it independently and it is the expand-then-contract hazard in data. I still class it residual, because it is a short failure of one admin action during a deploy, the fix is an ordering choice inside PRs 2 and 3, and no accepted rule's test or text is broken by it." Its suggested answer: "`PeopleLanding` could ride in PR 2." The round-2 fresh reader names `tenant-signup-checks-place` as precedent. Not probed against an old checkout.

**A3. The stale `/waitlist/status` redirect line (four raisers: CN2, DN1, F3, G4).** Task 4.3's Files line still lists a redirect for `/waitlist/status`, and Task 3.3 still says the waitlist pages' "redirects ship with the homes"; Step 3 says the route stays and "Only `/parent/dashboard` redirects to `/`". This is what remains of blocking findings C3 and D3. If the Files line were followed, "the family home's own `hx-get=\"/waitlist/status\"` panel would be redirected to `/` and load the home inside itself" (G4). All four class it residual because Step 3's "Only" and Step 5's "each embedded panel answers 200 as a fragment" prevent it. DN3 adds that PR 7's coverage fixture does not say how it counts this route.

**A4. "`t/security/operator-right.t` holds unchanged" (five raisers: CN4, AN5, DN4, FN1, G9).** The sentence was added by the edit that answered F1. Step 3 turns `/platform/tenants`, `/platform/runbook` and `/platform/revenue` into redirects, and the test asserts 200 on those paths with no `max_redirects`. Step 6 already says such tests are updated "to follow the redirect or request the new path". Direction: "A builder told \"unchanged\" sees a red security test and stops to report. Say \"its assertions hold at the new paths\"." FN1 adds that the file builds its own database without importing workflows, "so the new paths need the `platform-*` rows there." G9 adds that the new gate is narrower than the route guards for cases that do not exist today.

**A5. `platform-dashboard`'s operator holding (four raisers: CN5, AN6, DN5, FN2; with D5 and G15).** After the F1 edit, `platform-dashboard` still carries `requires_holding: operator` and is the only home whose menu lists the `platform-*` pages. With the right revoked, tenants, runbook and settings are served and no menu reaches them. Codebase: "An edge the plan's own home-resolution test would not notice." Direction: "Only matters with the right revoked, which is a test state today. Dropping `requires_holding` from the home ... would make home and pages agree." Architecture: "Matches the spec, so not a contradiction." D5 is the round-1 row from the other side: Alex's home lists only platform pages, so the platform's own tenant-admin pages (brand among them) are reachable only by typed URL. G15: the home's own template is not said to carry `page_requires`.

**A6. Which body of `copy_workflow` (two raisers: C9, G7).** Task 2.2 Step 1 cites `workflow-roles-data.sql` and says "the same body"; the current body is `workflow-provenance.sql`'s, which carries `authored_by`. Copying the cited file drops `authored_by` from new tenant copies, and `can_run` then looks for the run right in the wrong schema (C9). The round-2 fresh reader, round 3: "It is the residual most worth one clarifying word." Direction, round 2: "serious if it shipped, but every new tenant's `can_run` would then fail and the wide run goes red".

**A7. The predicate for `tenant-signup`, and `'platform_host'` (A5, D6, AN3, and DN2 part (a)).** `tenant-signup` is public on the platform host, so the #566 check there has to be about the request tenant. The round-1 edit names `'platform_host'`, which is not among Task 2.1's predicates and is not defined, and `require_operator`'s comment says the platform is "asked of the data, never of the platform's slug or id". AN3 also: an operator-edited database row for a platform template shadows the file and would lack the declaration.

**A8. Edited or skipped tenant copies lose navigation silently (two raisers: A10, D4).** A copy whose metadata differs is skipped by the homes migration; a tenant with an edited home template keeps the old body and gets the redirects without the panels. Architecture, round 2, lists it among "the nearest". Direction: "answered by listing skipped schemas before PR 4's redirects." The round-2 fresh reader: "a real operator hazard, bounded by \"nothing edits a held copy today\"".

**A9. Test rewrites the plan does not name (C13, F5, G1, G2).** An `offer-publishing/index` template moves `GET /offer-publishing` off the auto-run path ("about 12 unexpected failures", G1); 22 `get_ok` sites request `/admin/people` and `/admin/billing`, and 32 the teacher and parent dashboard routes, all of which are redirected (corrected at G's confirmation) and 67 Playwright lines (G2). The tasks say "Expected: PASS", and the plan's global rule turns an unexpected red into a stop-and-report.

**A10. What a lapsed tenant loses (two raisers: A9, G14).** People and Payments become landing pages behind `can_run`. G14: "This follows from the owner's ruling (ADR 008 amendment), so it is a consequence to know, not a defect", and, in its axes, "the one consequence of the amendment worth saying aloud before PR 3."

**A11. #566's open question (D12).** One raiser, and the direction lens lists it in both later rounds among its open direction points: the issue's last paragraph asks perigrin about ungranted tenant-level slugs, the plan rightly does not cover it, and "closing the issue buries it". "File it separately before closing."

### B. Other matters raised by more than one participant

- The Task 2.5 example pages are labelled the wrong way round, and one becomes a redirect in PR 3: C10, F4, G5
- POST error paths render the moved platform templates; dead template directories in PR 5's batch list; a POST to a thin workflow: C14, F6, G10
- The logo route and the session: "mount it before anything that reads `$c->session`" cannot be done by route order: C8, F7
- The gate's three distinct refusals behind a boolean `may_start_workflow`, and its cost per menu entry: A13, G8
- The `201 DONE` sites: three, as the plan says, where the spec says two; and the HTMX swap after the 302: F9, G11 (A15 also notes the count)
- The platform pages' authority: C15 (open; its raiser records that the F1 edit answers F1)

### C. Homes, menus and resolution

- `home_for` at sign-in sees an anonymous requester until the requester is passed: C7
- `home_url` and the `/teacher/` redirect use a slug literal where configuration should answer: A12
- The Settings panel is admin-only while `/admin/connections` admits staff: A11
- Default menus are not listed, and an empty menu passes Step 5: D8
- The family home metadata lands on `tenant-storefront` in `registry`, where `/` serves `registry-storefront`: D9
- Menu-link sweeps by GET start runs and metering events: D10
- Family menu entries that need a booking id: G12

### D. Authority, security tests and the record

- A third shipped `<slug>/index` (`parent_dashboard`), and helpers the fetch test cannot see: C17
- `no-sql-outside-dao.t` does not scan templates; the new test does not cover layouts and partials: A7
- ADR 006's cross-tenant test for the new places that run SQL: A14
- `requires_holding` unrecorded in ADR 004: A6
- The template declaration unrecorded in the spec and ADR 008: AN4

### E. Migrations and verifies

- The stored-label verify can stop a deploy on a row the migration was told to skip: A8

### F. Points participants mark as for perigrin

- Staff lose "my classes" and the week ahead when `/teacher/` redirects: C18. Direction, round 2: "the nearest to my D2 ... it is a point for perigrin, not a step that strands a page."
- Students cannot refund or change their own booking; "state it, since it is one of the two points left to perigrin": D11
- The no-"studio" copy rule reaches marketing lines that use the word for the artist's workplace: G13

### G. Smaller wording and steps

- Which workflow answers 500 today: C12
- Contrast rule 2 is implied by rule 1, so one planned test case cannot be written: C16
- A utility class, the Playwright project, and the spec's count: A15
- Flash messages lost across the People redirect: G3

### Residuals their raisers say are answered

C11 and D7, both the CLI-authority point that A4 raised as blocking. Codebase, round 2: "the edit answers it and matches the code". Direction, round 2: "D7 is answered."

### What participants asked for, in their words

- architecture: "Shipping the class (and the helper) one PR before the data that names it"; "One sentence in the spec, in PR 2" for the template declaration; "A one-line note in ADR 004 in PR 2"; have the homes migration "`RAISE NOTICE` each skipped schema and put the list in the PR description".
- direction: say "its assertions hold at the new paths"; name the predicate for `tenant-signup`; "Run the same pre-check before PR 4's redirects"; file #566's open question "separately before closing".
- codebase: "Dropping the holding from the home (and letting the gate hide the two operator entries) would answer" CN5; check the thrown refusal "under Registry's `DBTemplates` renderer".
- round-2 fresh reader: C9 "is the residual most worth one clarifying word."
- round-3 fresh reader: G13 is "Worth a word with perigrin before PR 1's copy pass"; G14 is "worth saying aloud before PR 3."

## Record

The working ledger, each participant's report for each round, the author's two responses and the probes are in the session's scratch directory (`/tmp/claude-0/s/494870527158/scratchpad/assess-plan2/`) and are not part of the repository. This minute carries every finding in brief and the record of each round; the participants' reports are quoted here only where a statement is attributed to them.
