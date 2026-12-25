# ABOUTME: Minute of the crochet:assess session on the page rendering plan, step 3 of the Markdown pages design.
# ABOUTME: Records who sat, each finding as a ledger row, and the residuals carried to refinement.

# Assessment minute: the page rendering plan

Subject: `docs/superpowers/plans/2026-12-25-page-rendering.md`. Drafter: the session that wrote the plan, so not counted as independent. `paad` is not installed; the participants covered contradictions, ambiguity and security.

## Ledger

| id | raiser | round | class | section | consequence if it ships | answer | status |
|---|---|---|---|---|---|---|---|
| A1, B1 | A, B | 1 | blocking | Calls, tasks 2 and 4 | a `#` heading vanishes in layout `app` and in fragments | the heading stays unless the layout prints it | open |
| A2, B2 | A, B | 1 | blocking | Tasks 3, 8 | the storefront loses its width, background and wrapper | `frame` and `description` in the contract | open |
| A3 | A | 1 | blocking | Task 8 | a criterion that cannot pass: the family's panels need a script today | the test says what works without one | open |
| A4, B5 | A, B | 1 | blocking | Focus 3, calls | a promise that is false, and `coordinates` erased | promise corrected; unknown address keys are kept | open |
| A5 | A | 1 | blocking | Task 1 | the list cannot be built before themes exist | *converted* is read from disk | open |
| A6, B3 | A, B | 1 | blocking | Tasks 2, 4, 5 | typed answers and errors by field, which the owner approved, dropped without a word | both are built, for converted pages | open |
| B4 | B | 1 | blocking | Tasks 2, 3, 5 | values, lists and answers have no source; the stash gives wrong ones | `data` in the contract | open |

## Residuals, carried to the issues

| id | For | What |
|---|---|---|
| A7 | Tasks 7, 8 | The step reads the catalog and the component would read it again (about 200 queries for 40 sessions). One read for each `program-list`; a test counts the queries. |
| A8 | Tasks 5, 6, 8 | These tests change too: `template-import-named.t`, three subtests of `db-template-renderer.t` (move to an unconverted page), seven of `template-edited-rows.t`. |
| A9 | Tasks 5, 8 | Leave converted names out of `edited_rows`, or each deploy logs them. |
| A10 | Tasks 5, 8 | The operator's `.ep` editor must not list a converted page: an edit there would change nothing. |
| A11 | Task 3 | `no-inline-scripts.t`, `self-hosted-scripts.t` and `no-studio-copy.t` read `themes/` too. |
| A13 | Task 5, 9 | Take the note out of the parameters before the step runs. `Object::find` orders by `created_at`, which `theme_pages` lacks. The handler must not add a CSRF field: a hook does. |
| B6 | Task 3 | `roles` is `everyone` or a list; a component without it dies at load. |
| B7 | Task 5 | The note also holds the version and revision, for step 7. |
| B8 | Task 3 | `%request` holds the tenant, person, roles, run, the step's data, the form's address, errors, query, block number and heading level. A component may declare `script`. |
| B9 | Task 9 | `current( $db, $page, $base_version )`, so own pages of two versions never mix. With `theme_is_own` false, `page_for` uses `theme_version`. Step 7's built pages have no shipped contract. |
| B10 | Task 9 | Cache by tenant and id, bounded. `clock_timestamp()`, not `now()`, for `saved_at`. |
| B11 | Task 4 | Component templates come from the shipped file, never a `templates` row of that name. |
| B12 | Task 3 | Refuse an `index` page in a theme until `Workflows::index` and the `/:workflow` guard ask `page_for`. |
| B13 | Tasks 2, 5, 8 | The filter form posts to the address of the page it is on. A required select with no default keeps an empty first choice. Say that layouts, styles, scripts and workflows join the theme before the first upgrade. |

Shown to work by A's prototype: the `page` handler, the layout loop, `<title>`, fill-in with a signed note, and components from `.ep`. `t/controller/location-management.t` passed unchanged on it.
