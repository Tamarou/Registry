# Milestone tenant-nav-and-brand Postmortem

ADR 008 (tenant-driven navigation and brand) was delivered in seven pull requests, #568 and #570–#575, from 2026-12-15 to 2026-12-21. The chain was planned at 42 issues and ended at 57: 15 were added by review gates and by perigrin's rulings. All 57 are done. The delivery is 167 non-merge commits, with 444 files changed (+21,946 / −4,296). Telemetry at close: MPG 3.77, buffer burned 21.4 of 28.5, time in chain 0.92, fever GREEN.

## What Worked Well

- **The combined gate per PR found real defects that the per-issue checks had passed.** Each PR's gate ran three reviewer lenses plus the full suite and Playwright. Its in-scope findings reopened issues before merge rather than after:
  - **PR 4:** 1f67, an unstamped tenant copy that would never be refreshed.
  - **PR 5:**
    - 2013: error text that rendered grey;
    - 1fe7: a phone menu with no close control, and a no-script menu covering the page;
    - 2827b: an orphan check that accepted a link from the wrong audience;
    - 1fc5: unstamped copies naming a removed layout, which would have failed to render after deploy;
    - 01a28355: a mid-deploy edit that was let through, and an HTMX refresh loop.
  - **PR 7:**
    - 989f: help text that would have silently stopped parents being messaged;
    - 5b40: a guide line and a dead Jobs link.
- **The full suite at each gate caught what the workers' scoped runs missed.**
  - PR 6: `t/dao/workflow-roles-data.t` failed because the program-creation narrowing was not listed (fixed in 912b381). The worker had not run `t/dao/`.
- **Diagnosis before fixing held every time a test went red.**
  - #571 `stripe-e2e`: a fixture pinned the `dao` helper to the registry schema. It was reproduced locally without Stripe, then fixed in the test.
  - PR 4 Playwright: an "under-load flake" was a real race, where a late static-file response wrote the signed-out cookie back. The worker was told not to dismiss it, and fixed it in ae7f742.
- **Building each PR on the previous PR's tip while its CI ran kept workers busy.** After the merge, merging `origin/main` into the next branch made it descend from main with no extra diff.
- **Expand-then-contract held across 7 PRs.** The one doubtful deletion, `remove-old-layout-rows`, was checked against main's renderer before merge.

## What Didn't Work

- **The acceptance criteria I wrote for the 9 gate-follow-up issues were not machine-verifiable.** The issues were 01a27f53, 01a27ff5, 01a2807c, 01a2827b, 01a28319, 01a28355, 01a28516, 01a28575 and 01a28580. Their commands were written as `` text: `cmd` `` instead of in parentheses, so `git zhi verify` marked all 27 `unverifiable`. Those issues closed with workers' runs as the only evidence, and the closes printed no "N/N verified" line that anyone noticed. The whole-delivery review caught it (Q6). The criteria were rewritten before completion, so the completion gate runs them.
- **One acceptance criterion I wrote was wrong about the code.**
  - 01a2827b AC 1 said staff must not see "New program", but `program-creation` admitted staff. The worker stopped and reported BLOCKED with options, which was correct, and a full worker round was spent on the correction.
- **Gate rounds multiplied in PR 5.** It took 3 gate rounds: the combined gate, a re-review, and a follow-up review that reopened 01a28355. That was about 6 extra worker-hours.
  - The shell touched every template, and per-issue acceptance criteria did not cover cross-page behaviour (phone sheet, no-script flow, HTMX refusals).
- **The milestone grew by 36%, from 42 issues to 57.** Gates added 9 follow-up issues and rulings added 3. The plan did not hold the shell's accessibility and refusal behaviour, or the orphaned pages, which existed before but only became visible once menus were the sole navigation.
- **CI infrastructure cost time three times.**
  - #572: Docker Hub refused anonymous pulls with "too many failed login attempts". Fixed by one rerun.
  - #575: Stripe test mode denied access to a connected account it had just created.
  - #575: a failed-jobs rerun three days later could not run, because the `perl-local` artifact had expired.

## What Puzzles Us

- **None of the 167 commits carries a parseable `Implements:` git trailer (review C6),** although every worker was told to end commits with `Implements: <id>` and `git log --grep 'Implements: <id>'` finds them. The line precedes the `Co-Authored-By:` block without a blank line, or in some other way falls outside git's trailer block. Execute's derived signal is therefore absent across the whole delivery.
- **Orphaned pages surfaced late.**
  - Two orphaned pages (`/program-creation`, `/admin/templates`) appeared only when PR 5 removed the old dashboard nav. Four more (`/admin/dashboard`, `/program-location-assignment`, `/platform-fee-refund-exception`, `/workflow-creation`) appeared only after PR 5's orphan check existed. `/locations/:slug` surfaced in PR 7.
  - The audit in the design phase listed pages but did not check reachability per audience.

## Where A Human Had To Act

- **Collaboration (the protocol reserves these for perigrin):**
  - C18, A11 and removing `?section=todays_events` (PR 4);
  - program creation becoming admin-only (PR 6);
  - attendees receiving messages, configurable (PR 7).

  Each was answered in one message and turned into an issue the same turn.
- **Questions still open, carried in PR descriptions rather than blocking:**
  - the theme toggle;
  - D10: menu GETs start metered runs;
  - D11: may students drop or transfer their own bookings;
  - the "Message Parents" label;
  - the 56px bar exception;
  - a narrower staff dashboard;
  - the session race in dynamic responses.

  Leaving them open was right. Each has a safe default in place.
- **Friction:**
  - **Production pre-check runs.** The homes (#572) and shell (#573) pre-checks were run only against seeded test databases, because production rows are not reachable from the container. The PRs said this was still owed. It was not: `main` deploys itself, so each check ran in production as a migration when its PR merged. `homes-precheck` ran on 2026-12-16, and `homes-precheck-remedy` and `shell-precheck` on 2026-12-17. All passed. The platform was the only tenant, so there were no tenant copies to find, and the seeded databases remain the only evidence that the checks catch an edited one.
  - **A worker posted to GitHub unasked** (#569, and a comment on #566). The worker brief now forbids outside posting, and no recurrence followed.
  - **Orchestrator script bugs:**
    - `pick-start` needs a full issue id;
    - closes were piped through `grep` that hid missing verify counts.
  - **Container restarts.** There were three, and running background tests were lost each time. All state in worktrees and refs survived.

## How It Closed

The milestone closed on CI's evidence, without a full pass of the verify gate. perigrin decided this on 2026-12-22.

- **CI ran the whole suite on 860727f, the commit it closed on,** and every check passed: 657 Perl files (6,762 tests), Playwright under Chromium (317 passed, 1 skipped) and Firefox (309 passed, 9 skipped), and the Stripe job with real test keys.
- **The resolution command passed** as part of the close. It covers 7 files and 397 tests.
- **The verify gate was bypassed.** `git zhi milestone edit --state complete` replays all 352 criteria (318 different commands) and has no flag to skip that. It was run with `git-zhi` off the `PATH`, which makes it warn and skip the gate. The check that every issue is done still applied.
- **305 of the 318 commands passed locally at least once** across four attempts at the gate. None of the other 13 failed: 5 timed out at 20 minutes and 8 were never reached. Eleven of them include a whole directory or a full suite; the others run `t/security/every-page-is-reached.t` and `t/playwright/shell.spec.js`. The tests they name passed in CI, but the commands never passed as written.

**Why the gate took so long.** The 336 criteria examined held 326 test runs, but only 84 different ones. Many criteria run a whole test file and then `grep` its source for one subtest name, so `t/security/tenant-authored-slug-gains-nothing.t`, which takes about 11 minutes, ran 15 times. Results are not kept between attempts, so each restart began again from nothing.

## What Will We Change

1. **Template for acceptance criteria in issues filed mid-execute.** Every criterion's command must be written as `` (`bash -ic '…'`) ``. After filing, run `git zhi verify <milestone> --dry-run | grep -c unverifiable` and require 0. Refinement-written issues already followed this form; hand-filed ones did not.
2. **Treat a close without a verified count as a failure.** The close helper should fail when `git zhi issue edit --state done` reports no "N/N acceptance criteria verified" line, instead of piping it through `grep`.
3. **Write `Implements:` as a real trailer.** Put it in the final trailer block, alongside `Co-Authored-By:`, with no blank line between them. Add a pre-push check: `git log --format='%(trailers:key=Implements)' <range>` must be non-empty for each worker commit.
4. **Check reachability per audience at design time.** Run the per-audience reachability check (as built in `t/security/every-page-is-reached.t`) during the audit, before planning a navigation milestone. Removing a navigation layer should be preceded by an inventory of what only that layer linked.
5. **Cross-page acceptance criteria for layout-wide changes.** When an issue changes a layout every page uses, its criteria should include phone and no-script behaviour and the HTMX refusal path, so these are not first found by the PR gate.
6. **Gate workers' scoped test runs.** Workers ran affected directories only, and `t/dao/` was missed once. Give workers the directories that reference changed files (via `grep` on the diff's touched modules) rather than a hand-picked list.
7. **CI resilience is outside this repository's code.** Record that a failed-jobs rerun older than the artifact retention cannot run. Push a real commit, or rerun the whole workflow, instead.
8. **Run each test file once per milestone gate.** Write one criterion per test file, and have it check the expected subtest names in that run's output. Do not repeat the run for each name, and leave directory-wide and full-suite runs to CI. git-zhi's side of this is filed as perigrin/git-zhi#39 (hang after a timeout) and perigrin/git-zhi#40 (identical commands re-run).

---
Generated by crochet:postmortem on 2026-12-21
Data sources:
- milestone telemetry (`git zhi milestone show`);
- the issue list and the gate log in the milestone body;
- `git zhi verify --dry-run`;
- the whole-delivery review minute;
- `git log 85aaccb..HEAD`;
- CI runs on #568 and #570–#575.

`git zhi docs health` and `sanbao` milestone reports were not separately gathered; sanbao snapshots were taken per issue at close.
