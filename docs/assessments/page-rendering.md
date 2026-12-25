# ABOUTME: Minute of the crochet:assess session on the page rendering plan, step 3 of the Markdown pages design.
# ABOUTME: Records who sat, each finding as a ledger row, and the residuals carried to refinement.

# Assessment minute: the page rendering plan

**Recommendation: accept.** Three rounds. In round 3 all four participants accepted, and nobody raised or held a blocking finding.

## The three axes

1. **Codebase:** fits. Prototypes of the `page` handler, the signed note, the refused form and the migration all worked on the real application or database.
2. **Architecture:** fits ADR 006 (one database role) and ADR 008 (authority in the page). Migrations only add.
3. **Direction:** steps 4 to 9 and the Claude connector fit on it. Three other shipped pages were written in the format on paper and can be carried.

Subject: `docs/superpowers/plans/2026-12-25-page-rendering.md`. Drafter: the session that wrote the plan, so not counted as independent. `paad` is not installed; the participants covered contradictions, ambiguity and security.

## Ledger

| id | raiser | round | class | section | consequence if it ships | answer | status |
|---|---|---|---|---|---|---|---|
| A1, B1 | A, B | 1 | blocking | Calls, tasks 2 and 4 | a `#` heading vanishes in layout `app` and in fragments | the heading stays unless the layout prints it | released, round 2 |
| A2, B2 | A, B | 1 | blocking | Tasks 3, 8 | the storefront loses its width, background and wrapper | `frame` and `description` in the contract | released, round 2 |
| A3 | A | 1 | blocking | Task 8 | a criterion that cannot pass: the family's panels need a script today | the test says what works without one | released, round 2 |
| A4, B5 | A, B | 1 | blocking | Focus 3, calls | a promise that is false, and `coordinates` erased | promise corrected; unknown address keys are kept | released, round 2 |
| A5 | A | 1 | blocking | Task 1 | the list cannot be built before themes exist | *converted* is read from disk | released, round 2 |
| A6, B3 | A, B | 1 | blocking | Tasks 2, 4, 5 | typed answers and errors by field, which the owner approved, dropped without a word | both are built, for converted pages | released, round 2 |
| B4 | B | 1 | blocking | Tasks 2, 3, 5 | values, lists and answers have no source; the stash gives wrong ones | `data` in the contract | released, round 2 |
| B14 | B | 2 | blocking | Tasks 2, 3, 4 | a refused form inside a component says nothing and loses what was typed | the list has a place without a form block; `%request` has `errors` and `typed` | released, round 3 |
| B6 | B | 1, promoted 2 | blocking | Task 3 | a component with a forgotten `roles` is shown to visitors | `roles` is `everyone` or a list; one without it dies at load | released, round 3 |
| C6 | C | 2 | residual; the drafter found it false | Task 10 | the pull request would describe a page that is not there | production's deploy log shows no edited row; the sentence is gone | answered |

## Residuals, carried to the issues

| id | For | What |
|---|---|---|
| A7 | Tasks 7, 8 | The step reads the catalog and the component would read it again (about 200 queries for 40 sessions). One read for each `program-list`; a test counts the queries. |
| A8 | Tasks 5, 6, 8 | These tests change too: `template-import-named.t`, three subtests of `db-template-renderer.t` (move to an unconverted page), seven of `template-edited-rows.t`. |
| A9 | Tasks 5, 8 | Leave converted names out of `edited_rows`, or each deploy logs them. |
| A10 | Tasks 5, 8 | The operator's `.ep` editor must not list a converted page: an edit there would change nothing. |
| A11 | Task 3 | `no-inline-scripts.t`, `self-hosted-scripts.t` and `no-studio-copy.t` read `themes/` too. |
| A13 | Task 5, 9 | Take the note out of the parameters before the step runs. `Object::find` orders by `created_at`, which `theme_pages` lacks. The handler must not add a CSRF field: a hook does. |
| B7 | Task 5 | The note also holds the version and revision, for step 7. |
| B8 | Task 3 | `%request` holds the tenant, person, roles, run, the step's data, the form's address, errors, query, block number and heading level. A component may declare `script`. |
| B9 | Task 9 | `current( $db, $page, $base_version )`, so own pages of two versions never mix. With `theme_is_own` false, `page_for` uses `theme_version`. Step 7's built pages have no shipped contract. |
| B10 | Task 9 | Cache by tenant and id, bounded. `clock_timestamp()`, not `now()`, for `saved_at`. |
| B11 | Task 4 | Component templates come from the shipped file, never a `templates` row of that name. |
| B12 | Task 3 | Refuse an `index` page in a theme until `Workflows::index` and the `/:workflow` guard ask `page_for`. |
| B13 | Tasks 2, 5, 8 | The filter form posts to the address of the page it is on. A required select with no default keeps an empty first choice. Say that layouts, styles, scripts and workflows join the theme before the first upgrade. |
| A14, B15, C3 | Task 4 | `lib/Registry/Controller/Workflows.pm` belongs in its files. One method answers a refused POST of a converted page, status 200, for HTMX and not. Every render passes the step's data whole, under one stash key; on `stay` it includes the result's `template_data`. |
| A15, B16 | Tasks 4, 5 | `errors` stays a list of sentences. A step adds `field_errors`, `{ id => sentence }`, each also in `errors`; add it to `@TRANSIENT_KEYS` and to what `stay` copies. The base step's `{ field, message }` is taken too. |
| A16, B17, C2 | Tasks 2, 4 | On a refusal the typed answers replace the stored ones, and a field the note lists that was not sent is blank (checkbox, `select-multi`). A file cannot be put back: say so to the person. |
| A17, B21 | Task 4, step 8 | Only a POST is answered with the page; Stripe's return keeps its redirect. `review` and `revise` still redirect: settle them when such a page is converted. |
| A18 | Step 8 | Back or a reload can send a refused POST again. A page that charges or books needs its own decision; record it in the design. |
| A20 | Task 4 | A refusal swapped into a page already on screen would show its heading twice: set `title_is_shown`. |
| A21 | Task 5 | When the street, city, state, postal code or country changes, drop `coordinates`. |
| B18 | Tasks 2, 4 | Key errors and typed answers by form, then field. The note names the form that was sent. |
| B19, C1, B13 | Tasks 2, 5 | **A criterion:** a `select` with no answer and no default starts on an empty choice, an optional one always has it, and a blank value is never "(current)". A new location has no time zone chosen, and a browser will not send the form until one is. |
| B20 | Task 4 | The handler supplies `tenant.name`; `data` adds the page's own values. |
| C4 | Task 8 | As A7: one read of the sessions on sale for each view, however many blocks. |
| C5 | Step 4 | A slug with a dot or an apostrophe cannot be named in an option. Settle before the editor opens. |
| C7 | Task 4 | `$c->layout` in a handler ignores the fragment rule; do not set a layout when `_htmx_fragment` is set. |
| B6, A | Task 3 | A criterion: a component without `roles` dies at load. |
| B17, A16 | Tasks 2, 4 | A form in a component has no note: its `typed` is the whole answer, and a field missing from it was left blank. |
| B14, A | Step 8 | The list stands above the form block that was refused; for a component's form, at the top of the page. |
| A, B | Tasks 6, 10 | Read the log of the last deploy before the conversion ships: after it, every stored copy is listed, for having no file. |
| D1 | Task 9 | `t/dao/workflow-run-entitlements.t` and `t/database/backfill-platform-entitlements.t` create a tenant on an older schema: insert their rows with SQL. Regenerate `sql/test-schema.sql`. |
| D2 | Task 9 | Follow `waitlist-entries` for the loop, not `metering-events-holder-in-registry`, which leaves out `registry` and skips a schema without the table. The verify checks `registry` and every tenant schema that exists. |
| D3 | Task 9 | `saved_by` has no foreign key, as `tenant_brands.updated_by`; `saved_at` defaults to `clock_timestamp()`; `find` orders by it. |
| D4 | Step 4 | As C5: a location's slug may hold punctuation. |

Shown to work by A's prototype: the `page` handler, the layout loop, `<title>`, fill-in with a signed note, and components from `.ep`. `t/controller/location-management.t` passed unchanged on it. In round 2 A also tried the refused form as the answer to the POST, in Chromium with and without JavaScript: refused twice, reloaded, Back and Forward.

## Rounds

| Round | Revision | A, fit with the live application | B, design and security | C, fresh | D, fresh |
|---|---|---|---|---|---|
| 1 | `21e5f350` | modify | modify | | |
| 2 | `f79e8234` | accept | modify | accept | |
| 3 | `5aadeea2` | accept | accept | | accept |

## Not examined

Production's rows (its deploy log was read), Playwright beyond the refused form, a screen reader, and an old and a new release running side by side.
