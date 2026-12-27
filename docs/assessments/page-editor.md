# ABOUTME: Minute of the crochet:assess session on the page editor plan, step 4 of the Markdown pages design.
# ABOUTME: Records who sat, each finding as a ledger row, and the residuals carried to the issues.

# Assessment minute: the page editor plan

**Recommendation:** open. Round 1 is answered; round 2 follows.

Subject: `docs/superpowers/plans/2026-12-27-page-editor.md`. Drafter: the session that wrote the plan, so not counted as independent. Participants: A (fit with the application), B (security, and the admin who uses it), both on a prototype. `paad` is not installed.

## Ledger

| id | round | class | consequence if it ships | answer | status |
|---|---|---|---|---|---|
| A1 | 1 | blocking | with three steps, "Pages" opens the page edited last, and choosing another does nothing | one step, with addressed screens (task 5) | answered |
| A2, B4 | 1 | blocking | two tabs share a run, so a save overwrites a newer one without a word | the page and the opened revision are in the form (task 6) | answered |
| A3, B5 | 1 | blocking | a sign-in that ended loses the text, though the plan promised otherwise | the refusal shows the text to copy (task 6) | answered |
| A4 | 1 | blocking | the platform's admin, today's only one, gets no link | both homes' menus; the constraint speaks of the address (task 5) | answered |
| A5 | 1 | blocking | a page that is shown cannot wait for a promise; the answer breaks | the list reads as the storefront does (task 5) | answered |
| A6 | 1 | blocking | `save_p` cannot set `is_own` in its transaction | `make_own` (task 2) | answered |
| B1, A8 | 1 | blocking | the preview's frame stays empty: our own headers refuse it | the two headers, for two answers only (task 8) | answered |
| B2 | 1 | blocking | a link in the preview starts a real run | links have no address there (task 8) | answered |
| B3 | 1 | blocking | a parent's preview says "Loading…" for ever | made-up content in its place (task 8) | answered |
| B6 | 1 | blocking | the plan lets the operator in, and `roles` keeps them out | they stay out, as in every tenant's tools (task 5) | answered |
| B7 | 1 | blocking | Review Focus 3 describes what does not happen | corrected | answered |
| B8 | 1 | blocking | the preview is missing from what an admin sees, and saving is public at once | both are said | answered |

## Residuals, carried to the issues

| id | For | What |
|---|---|---|
| A7 | Task 2 | Save pressed twice says "Someone else saved". Look for the same text before looking for a newer one. |
| A9 | Task 6 | Refuse with `stay` and `template_data`; `errors` redirects on an `.ep` page and loses the text. Catch a rejected promise, or the answer is a bare 500. |
| A10 | Task 1 | 100,000 characters of honest headings, bold and links took 130 ms. Measure on the deployed machine, or allow 0.5 s. |
| A11 | Task 1 | 500,000 kept characters of the worst page are about 165 MB. "One page longer than that" cannot come from a save. |
| A12, B12 | Tasks 1, 2 | One reading at a time for each tenant, a short line, and "busy, try again" beyond it. Putting back does not count against the hourly limit. |
| A13 | Task 2 | A browser sends CRLF: make it LF before comparing and storing. |
| A14 | Task 5 | Follow `solo-grants-session-workflows` for Solo, not `retire-stale-workflows`. The new version leaves out `run:template-editor`. |
| A15 | Task 5 | The platform's own front page is `registry-storefront`, which is not converted. The platform's list says so beside its storefront, or leaves it out. |
| A16 | Task 5 | `t/unit/page-list.t` lists the new templates as Registry's own. |
| B9 | Task 8 | `tenant_role` asks the database: it must trust a person whom the server marked as made up. Give an id that exists nowhere. `may_start_workflow` remembers the real admin's answers in the stash. |
| B10 | Task 8 | Offer only the roles that can open the page. |
| B11 | Task 6 | After "Use Registry's pages again", the next save shows all older own pages again. The question names them. |
| B13 | Task 8 | The preview's policy is the whole one, with `sandbox` added. |
| B14 | Task 8 | The preview is always in light colours: say so beside it. |
| B15 | Task 6 | With JavaScript, warn before unsaved text is left. |
| B16 | Task 5 | An own page that is not shown any more is told on the admin's home as well, as the design says. |
| B17 | Task 6 | Plainer: "Your pages will no longer change when Registry improves its own. Everything else still updates, and you can go back at any time." |

## Said on the open questions

- Upgrading with version 2: right (B). Editing before the preview: acceptable, as long as no outside tenant gets the editor before the preview (B).
- Step 7, photos and #576 stay possible. #576's preview and apply fit `save_p` with `opened` (B).

## Rounds

| Round | Revision | A | B | C, fresh |
|---|---|---|---|---|
| 1 | `2eab88ad` | modify | modify | |
