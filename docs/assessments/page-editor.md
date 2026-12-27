# ABOUTME: Minute of the crochet:assess session on the page editor plan, step 4 of the Markdown pages design.
# ABOUTME: Records who sat, each finding as a ledger row, and the residuals carried to the issues.

# Assessment minute: the page editor plan

**Recommendation: accept.** Three rounds. In round 3 all four participants accepted, nobody raised or held a blocking finding, and no residual was promoted.

Subject: `docs/superpowers/plans/2026-12-27-page-editor.md`. Drafter: the session that wrote the plan, so not counted as independent. Participants: A (fit with the application) and B (security, and the admin who uses it) from round 1, C fresh in round 2, D fresh in round 3. A, B and C worked on prototypes, D by reading. `paad` is not installed.

## Ledger

| id | round | class | consequence if it ships | answer | status |
|---|---|---|---|---|---|
| A1 | 1 | blocking | with three steps, "Pages" opens the page edited last, and choosing another does nothing | one step, with addressed screens (task 5) | released, round 2 |
| A2, B4 | 1 | blocking | two tabs share a run, so a save overwrites a newer one without a word | the page and the opened revision are in the form (task 6) | released, round 2 |
| A3, B5 | 1 | blocking | a sign-in that ended loses the text, though the plan promised otherwise | the refusal shows the text to copy (task 6) | released, round 2 |
| A4 | 1 | blocking | the platform's admin, today's only one, gets no link | both homes' menus; the constraint speaks of the address (task 5) | released, round 2 |
| A5 | 1 | blocking | a page that is shown cannot wait for a promise; the answer breaks | the list reads as the storefront does (task 5) | released, round 2 |
| A6 | 1 | blocking | `save_p` cannot set `is_own` in its transaction | `make_own` (task 2) | released, round 2 |
| B1, A8 | 1 | blocking | the preview's frame stays empty: our own headers refuse it | the two headers, for two answers only (task 8) | released, round 2 |
| B2 | 1 | blocking | a link in the preview starts a real run | links have no address there (task 8) | released, round 2 |
| B3 | 1 | blocking | a parent's preview says "Loading…" for ever | made-up content in its place (task 8) | released, round 2 |
| B6 | 1 | blocking | the plan lets the operator in, and `roles` keeps them out | they stay out, as in every tenant's tools (task 5) | released, round 2 |
| B7 | 1 | blocking | Review Focus 3 describes what does not happen | corrected | released, round 2 |
| B8 | 1 | blocking | the preview is missing from what an admin sees, and saving is public at once | both are said | released, round 2 |
| A17, C1 | 2 | blocking | a link on another site publishes a page: a GET that starts a run gives the first step what the address holds | the rule is mended for every workflow, before the editor (a pull request of its own); task 5 tests it | released, round 3 |
| B18 | 2 | blocking | the list never says that a page's location is gone | `ThemePage` looks the records up (task 5) | released, round 3 |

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
| C2 | Task 3 | **The most important.** A page of 2,300 `program-list` blocks is read in 0.09 s and costs 3.2 s at each visit. At most 20 platform web components in a page, as an error of `Check`. |
| A18, C8 | Task 5 | The step has no controller. The template asks `page_for`; the records need a method of `ThemePage`. |
| A19 | Task 6 | Signed out with a good token, the role check redirects and the text is lost. Test both ways. |
| A20, C3 | Tasks 2, 6 | One's own save is called someone else's after Back, and after "Use Registry's pages again". Say who saved and when. `opened` always names the newest revision there is. |
| A21, A22 | Task 6 | After a save, link to `/page-editor?page=NAME`. `stay` asks for the page's data without parameters, so the step puts the whole screen into `template_data`. |
| A23 | Task 5 | `t/database/admin-dashboard-home.t` changes with the menu. |
| B19 | Task 6 | Show typed text again only to a request whose `Origin` is this site's, and at most 102,400 characters. |
| B20 | Tasks 6, 8 | Preview pressed after the sign-in ended: say so inside the frame. The sign-in link of the page with the text opens a new tab. |
| B22 | Task 6 | "Everyone sees this at once" and the link to the page, with a test. |
| B23 | Task 8 | Only an admin may ask for a preview. The files lack family-home's template. The rule on links covers the finished page with its layout, and `area` and SVG links. |
| C4 | Task 2 | `theme-page-is-text.t` looks for `save` and would not see `save_p`. It belongs to task 2: only the editor's step may name it. |
| C5 | Tasks 4, 6 | An example such as `main-hall` passes the check and is refused by the save. List the tenant's own locations and program types, and use a real one. |
| C9 | Task 5 | As A15. |
| C10 | Task 5 | The migration moves holders of the version before, as earlier ones did. |
| A25, B19 | Task 6 | The page that shows typed text again holds no form and no token, its layout included, and is not given to another site's request: a session that it began would sign the admin out. Test: it sets no cookie. |
| A26, B24 | Task 5 | The test of links covers a session with a run, and HEAD. What must not change is `theme_pages` and `theme_settings`: a first visit does add a run. |
| C11 | Task 6 | Someone else signed in in another tab: the run is no longer theirs, and Save answers 404 without the text. Answer as for a sign-in that ended. |
| D1 | Task 5 | The platform may not hold Solo itself. The migration moves any holder. |
| D3 | Task 5 | As A23. |
| D6 | Tasks 2, 6 | As A20, C3. |
| B21 | Its own pull request | Another site can sign out whoever visits it: the refusal of a form without our cookie begins a session. Mended with the rule about links. |
| C6 | Task 6 | As A9: a reading that dies must not lose the text. |
| D2 | Task 5 | As A14: Solo's new version leaves out `run:template-editor`. |
| D4 | Task 5 | As B24. |
| D5 | Tasks 5, 6 | Task 5 tests who may enter; each action's test comes with the action, in task 6. |
| D7 | Task 2 | A text that is the same as the newest stores nothing, but `make_own` is still done. |
| D8 | Tasks 1, 2 | `read_p` and `save_p` keep the last argument that names another theme, for tests. |
| D10 | Task 8 | As B13: an answer with its own policy loses the usual one, so the preview sends both in one. |
| D11 | Task 5 | The migration of the menus locks `registry.tenants`, as `theme-pages` does, for a signup that is open. |
| D9 | Tasks 4, 6 | Nothing gives a shipped page's text, which the editor opens and "Start this page again" puts back. |

**These must be criteria, not notes,** because a promise of the plan rests on them (C, round 3): C2, A9, A19, C4, and A20 with C3.

## Said on the open questions

- Upgrading with version 2: right (B). Editing before the preview: acceptable, as long as no outside tenant gets the editor before the preview (B).
- Step 7, photos and #576 stay possible. #576's preview and apply fit `save_p` with `opened` (B).

## Rounds

| Round | Revision | A | B | C | D |
|---|---|---|---|---|---|
| 1 | `2eab88ad` | modify | modify | | |
| 2 | `819d3186` | modify | modify | modify | |
| 3 | `1ff89ea1` | accept | accept | accept | accept |

## Settled after the assessment

- The editor is the platform's alone until the preview ships: `page-editor` is in the list of workflows that are never copied, and the Solo version moves to the milestone `page-preview` (chain, 2026-12-27).
- A page may take half a second of processor time to read, not a quarter (A10).
- On the screens the shipped page is "the original page", because an admin may not know the name Registry.
