# Page Editor Implementation Plan

> **For agentic workers:** built through crochet: `crochet:assess`, `crochet:refinement`, `crochet:chain-review`, `crochet:execute`. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** a tenant's admin changes the words, order, fields and platform web components of the tenant's pages in the browser, sees the result before anyone else does, and can always go back.

**Architecture:** the editor is a workflow, `page-editor`, for admins. Its steps read and save only through `Registry::DAO::ThemePage`. Text from a browser is read in a process of its own, which is stopped when it takes too long, so the one server process never waits for it. The preview is the real page, for a made-up person, in a frame where no script runs and no form can be sent.

**Tech Stack:** Perl 5.42 with Object::Pad, Mojolicious (`Mojo::IOLoop::Subprocess`), HTMX, PostgreSQL with Sqitch, Playwright.

**Spec:** `docs/superpowers/specs/2026-12-23-markdown-pages-design.md`, "Editing", "Themes and versions", and step 4 of "Order". What exists is in `docs/architecture/pages.md`, "A tenant's own page".

## Two pull requests

1. **Editing:** the list, the text box, save, history, going back (tasks 1 to 6).
2. **Preview** (tasks 7 and 8).

The first is useful alone, because a page with a mistake is never saved and any version can be put back. Each ends with the full suites, a review of the whole branch, perigrin's approval and a check of the deploy.

## What an admin sees

1. **Pages,** in the admin's menu. A list of the pages, by the name people see: as it came, changed (by whom and when), or needing attention.
2. **Edit** opens a text box. Beside it is what this page may use: its values, lists, fields and platform web components, each with a sentence and an example to copy.
3. **The first save asks:** "Make this site your own? You can change every page. Registry will no longer upgrade it for you."
4. **A mistake** keeps the text as typed and lists every error with its line. Nothing is saved.
5. **Someone else saved meanwhile:** nothing is saved. Both versions are shown, with "Save mine" and "Take theirs".
6. **History** lists the versions. Any of them can be looked at and put back. "Start this page again" puts back the page as it came.
7. **"Use Registry's pages again"** shows everyone the shipped pages. The tenant's own are kept, and one button returns to them.

## Global Constraints

- Nothing an admin can save runs code, on the server or in a browser. Text a tenant saved never reaches the Perl template compiler, by any path.
- Text that came from a browser is never read in the server's own process before it has been read once within the limit.
- Only an admin of the tenant edits its pages: the workflow's `roles` is `[admin]`, and each step checks who is asking again before it saves.
- An admin can always reach the editor. It is an `.ep` page of Registry's, and no page of a tenant can hide it.
- What a tenant made or chose is kept in its own schema (ADR 009).
- Every screen of the editor works without JavaScript.
- No SQL outside `lib/Registry/DAO`. Migrations only add. Design system classes only, no inline scripts.
- "Tenants", never "studios"; "platform web component", never "widget". No customer or AI model names.
- 100% of tests pass; no skips; no mocks of Registry's own code.
- From the postmortems: one criterion for each test file; a promise becomes a test in the first task it touches; documents are written beside the last building task, by someone who follows them once.

## Calls made here, to check while reading

- **Upgrading waits for version 2.** The design asks for "Upgrade" and "Not now" with this step. There is one version, so nothing could be shown, tested or used. It is built with the first new version, and no tenant can be moved before that. "Use Registry's pages again" is in this step.
- **Making a site its own copies nothing.** The design copies all page sources at that moment. A version is never taken out (ADR 009), so a page that was not changed can come from its version's file, with the same result.
- **The workflow is called `page-editor`,** not `template-editor` as in the design. That slug belonged to the editor that was removed, and a test holds that it is gone.
- **A page may take a quarter of a second of processor time to read.** Tried on 2026-12-27: Registry's own page takes 10 ms with the extra process, 100,000 characters of plain words 8 ms, and 100,000 characters of nested marks were stopped after 284 ms while the server went on serving.
- **A new shipped workflow needs a new version of Solo,** as every one before it. No tenant other than the platform holds Solo today, so nobody has to accept it.
- **Two pages can be edited at first:** the storefront and the location form. The others follow as they are converted (step 8).
- **Limits on saving:** 60 saves an hour for each tenant, counted in the table, so that a script cannot fill it.

## Files

| File | Holds |
|---|---|
| `lib/Registry/PageReader.pm` | Reads texts in a process of its own, with the limit |
| `lib/Registry/DAO/ThemePage.pm` | `save_p` in place of `save`; the check that nobody saved in between |
| `workflows/page-editor.yaml` | The workflow |
| `lib/Registry/DAO/WorkflowSteps/PageEditor/{List,Edit,History}.pm` | Its steps |
| `templates/page-editor/{pages,edit,history}.html.ep` | Its screens |
| `lib/Registry/Theme/Help.pm` | What a page may use, in words, from its contract and components |
| `lib/Registry/Controller/PagePreview.pm`, `templates/page-editor/preview.html.ep` | The preview |
| `sql/*/page-editor.sql` | Solo's next version and the menu entry |

## Tasks

### Task 1: Reading a text within a limit

**Files:** Create `lib/Registry/PageReader.pm`, `t/unit/page-reader.t`. Modify `lib/Registry/Plugin/Pages.pm`.

**Produces:** `Registry::PageReader->read_p( [ { version, name, source }, ... ] )`, a promise of `[ { errors => [...] }, ... ]`, in order. It forks with `Mojo::IOLoop::Subprocess`. A reading that uses more than 0.25 s of processor time, or 5 s of clock, gives one error, `too_slow`: "This page takes too long to read. Make it shorter, or use fewer marks inside each other." A process that dies any other way rejects the promise. At most two run at a time, and the others wait in line.

- [ ] Tests: a good page; one with errors; one that is too slow, with a page after it that is still read; the process is gone afterwards; the server answers other requests meanwhile; the database handles of the server still work; ten readings at once run two at a time.
- [ ] The plugin keeps pages by the length of their sources, 500,000 characters in all, in place of 500 pages. Test: the oldest goes first, and one page longer than that is read and not kept.

### Task 2: Saving

**Files:** Modify `lib/Registry/DAO/ThemePage.pm`, `lib/Registry/PageFormat/Check.pm`, `lib/Registry/Theme/V1/ProgramList.pm`, `themes/1/components/program-list.html.ep`, `public/css/app.css`, and their tests.

**Produces:** `ThemePage->save_p( $db, { page, source, base_version, saved_by, opened } )`, a promise of `{ errors }`, `{ page }` or `{ newer => $revision }`. `opened` is the id of the revision that was open, or undef for the shipped page. `save` is gone: only this can store a page.

- [ ] It reads through `PageReader`, then stores in one transaction, under a lock for that page, after it has looked for a newer revision. Test with two processes: one wins, the other gets `newer`.
- [ ] A text that is the same as the newest revision stores nothing.
- [ ] The limit of saves for each hour, with an error that says when to try again.
- [ ] An option of the type `record` takes any text of one line, up to 200 characters, because a location's short name may hold a dot or an apostrophe. Whether there is such a record is `save_p`'s question, and its message names the closest ones.
- [ ] What two reviews left: styles for headings below the second level, and for text outside a block on a page of full width; an empty list has a normal height; and only one `h1` when the page has a title of its own.

### Task 3: What a page may use

**Files:** Create `lib/Registry/Theme/Help.pm`, `t/unit/theme-help.t`. Modify `lib/Registry/Theme.pm`, `lib/Registry/Theme/V1.pm`.

**Produces:** `Registry::Theme::Help->of( $theme, $page_name )` returns `{ values, lists, fields, components }`, each entry `{ name, describe, example, required }`. A contract's values, lists and fields each get `describe`, a sentence for people; a contract without one dies when the version is loaded.

- [ ] Every example, put into a page of that contract, passes the check. The test makes them from the contracts, so a page converted later is covered.

### Task 4: The workflow and its list

**Files:** Create `workflows/page-editor.yaml`, `lib/Registry/DAO/WorkflowSteps/PageEditor/List.pm`, `templates/page-editor/pages.html.ep`, the migration `page-editor`, `t/controller/page-editor.t`, `t/database/page-editor.t`. Modify `workflows/admin-dashboard.yml`.

- [ ] The list, by workflow and then by step, with each page's state. "Needing attention" is asked of `PageReader` once for all, in one process.
- [ ] The migration publishes Solo's next version with `run:page-editor`, and puts "Pages" into the admin's menu, in `registry` and every tenant schema, keeping menus that a tenant changed. Follow `retire-stale-workflows` for Solo.
- [ ] Who may open it: an admin; the platform's operator acting as the tenant. Not staff, a parent, a student, a visitor, or another tenant's admin, for the page and for every POST.

### Task 5: Editing, and history

**Files:** Create `lib/Registry/DAO/WorkflowSteps/PageEditor/{Edit,History}.pm`, `templates/page-editor/{edit,history}.html.ep`, `t/playwright/page-editor.spec.js`. Modify `t/controller/page-editor.t`, `t/security/theme-page-is-text.t`.

- [ ] `Edit`: the text box, what the page may use, and the actions of "What an admin sees", 2 to 5. A refusal is answered with the page and the typed text. The text is never kept in the run, which holds only the page's name and the opened revision.
- [ ] The question before the first save is part of the form, so it works without JavaScript: the save is refused until the box is ticked. A yes sets `is_own` in the transaction of the save.
- [ ] `History`: the revisions, one of them shown as text, "Put this one back", "Start this page again", "Use Registry's pages again" and its opposite. Putting back saves a new revision, through `save_p`.
- [ ] Hostile texts in the text box, the errors and the history are shown as text: `</textarea>`, scripts, Perl, `{{tenant.name}}`.
- [ ] A visitor on the storefront sees a save at the next request, a mistake never, and "Use Registry's pages again" at once.
- [ ] In a browser, with and without JavaScript, on a phone's width: open, break, mend, save, look at the storefront, put back. The keyboard's focus goes to the errors after a refusal.

### Task 6: First pull request

- [ ] `docs/architecture/pages.md`, and a guide for admins, `docs/guides/editing-pages.md`, followed once by someone who has not seen the editor.
- [ ] Whole suites, the review by requests, the deploy rehearsed, pull request, CI, approval, merge, deploy check.

### Task 7: The preview

**Files:** Create `lib/Registry/Controller/PagePreview.pm`, `t/controller/page-preview.t`, `t/security/preview-shows-nobody.t`. Modify `lib/Registry/Theme/{Component,V1}.pm`, `lib/Registry/Plugin/Pages.pm`, `templates/page-editor/edit.html.ep`.

**How:** "Preview" sends the text, unsaved, to `POST /page-editor/preview`, into a frame beside the text box. Without JavaScript it works the same, because a form can be sent to a frame. The text is read within the limit first. The answer is the page in its own layout, for a visitor, parent, student, staff member or admin, as the author picks.

- [ ] The frame is `sandbox=""`, and the answer has `Content-Security-Policy: sandbox` as well, for someone who opens it alone. So no script runs, no form can be sent, and no part of the page can fetch anything.
- [ ] The person is made up, with no id that exists. A contract gives `example`, made-up data for its page, and a component gives `example` where `data` would show something of a person. A component that has roles and no `example` dies when the version is loaded, so that none is forgotten.
- [ ] Programs, places and prices are the tenant's real ones.
- [ ] `preview-shows-nobody.t`: a tenant full of families, bookings and payments, every page, every component and every role: no name, address, amount or date of a real person is in any preview. It is made from the theme, so a page converted later is covered.
- [ ] A preview stores nothing: the same rows before and after.

### Task 8: Second pull request

As task 6.

## Review Focus

1. An admin pastes a page from a word processor: curly quotes, tabs, Windows line ends, 80,000 characters.
2. Two admins edit the same page, or one in two tabs.
3. A location named in a page is renamed: the list needs attention, and the storefront goes on without that block.
4. An admin's sign-in ends while they write. After signing in again, the text is not lost.
5. A tenant's page breaks for every visitor, and the only admin has a phone.

## What this does not do

Photos, a tenant's stylesheet, pages of workflows that a tenant built, converting more pages, upgrading, a visual editor, and saving drafts.
