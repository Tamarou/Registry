# Page Rendering, Contracts and Storage Implementation Plan

> **For agentic workers:** built through crochet: `crochet:assess`, `crochet:refinement`, `crochet:chain-review`, `crochet:execute`. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Registry shows real pages from Markdown: the location form and the tenant storefront, each checked against its contract, and a tenant's own version of a page when it has one.

**Architecture:** A theme is a numbered bundle on disk: page sources, contracts and platform web components. A new template handler, `page`, turns a parsed page into HTML inside the layouts we have. `Registry::Controller::render` picks it for any page the tenant's theme holds; every other page still uses its `.ep` file. A tenant's own pages are stored as revisions in its schema and replace the shipped ones by name.

**Tech Stack:** Perl 5.42 with Object::Pad, Mojolicious, `Registry::PageFormat`, PostgreSQL with Sqitch, Playwright.

**Spec:** `docs/superpowers/specs/2026-12-23-markdown-pages-design.md`, step 3 of "Order". The format is described in `docs/architecture/pages.md`.

## Two pull requests

1. **Rendering and the location form** (tasks 1 to 6). Only admins and staff see the location form, so the first page to change is a private one.
2. **The storefront and storage** (tasks 7 to 10). This changes the page families open first.

Each ends with the full suites, the owner's approval, and a check of the deploy.

## Global Constraints

- Nothing an admin can save runs code, on the server or in a browser. Text a tenant saved never reaches the Perl template compiler, by any path.
- A page is shown only when `Registry::PageFormat::Check->check` returns no errors.
- Everything from a page or a value is escaped, in attributes too. A value is inserted as text, never as Markdown or HTML.
- Every page works without JavaScript wherever it does today.
- A platform web component checks the person itself, every time.
- No SQL outside `lib/Registry/DAO`. Migrations only add. `Registry::PageFormat*` stays free of the rest of Registry.
- Only shipped code decides who may see a page. Registry::Guard's page authority covers the `page` handler, through `add_page_handler`.
- The existing tests of a converted page pass unchanged, except where they check markup the conversion was meant to change. Each such change is listed in the pull request.
- Design system classes and custom properties only. No inline scripts.
- "Tenants", never "studios"; "platform web component", never "widget". No customer or AI model names: the repository is public.
- 100% of tests pass; no skips; no mocks of Registry's own code.

From the last postmortem: a promise becomes a generated test in the first task it touches, and every new assertion is broken once to see it fail.

## Calls made here, to check while reading

- **A page's first `#` heading is its title.** The workflow layout already prints the title at the top, so there the heading is not printed again. In layout `app`, and in an HTMX fragment, no layout prints it, so it stays where it stands as the page's `h1`. A page without one uses the contract's title.
- **The address fields lose the box around them.** The format has no groups. The fields and their order stay.
- **The storefront becomes two platform web components:** `family-home` (a parent's or student's panels) and `program-list` (the filters and the programs). Their HTML is today's, moved whole.
- **`country`, `unit` and `coordinates` stop being erased.** Today, saving a location through this form drops all three. Filling in what a page leaves out keeps the first two. The step does not read `coordinates`, so it keeps every key of the stored address that it does not know.
- **A form without a valid note behaves as it does today,** so it still loses `country` and `unit`. That is a page loaded before the deploy, or a program that posts directly.
- **A refused form keeps what was typed, on converted pages.** Today it is sent back with the stored values. The answer to a refused form is the page itself, not a redirect, so nothing typed has to be kept anywhere.
- **Each field shows its own error, and the form lists them all.** A step says which field an error belongs to as its page is converted; an error without a field is in the list only.
- **No version is recorded on a workflow run yet.** There is only version 1. It comes with upgrading, in step 4, and a run without one is on version 1.
- **No time limit on reading yet.** Only shipped pages are read here, once per process. A limit has to stop a running C library, so it needs a separate process. That belongs with the editor, where tenants save. `save` in task 9 must not be reachable from a browser before then.

## Files

| File | Holds |
|---|---|
| `themes/1/pages/<workflow>/<step>.md` | Page sources |
| `themes/1/components/<name>.html.ep` | The HTML of each platform web component |
| `lib/Registry/Theme.pm` | One version: its pages, contracts and components |
| `lib/Registry/Theme/V1.pm` | Version 1's contracts and list of components |
| `lib/Registry/Theme/V1/<Name>.pm` | One platform web component |
| `lib/Registry/Theme/Component.pm` | What every platform web component does |
| `lib/Registry/PageHtml.pm` | A page's tree to HTML |
| `lib/Registry/Plugin/Pages.pm` | The `page` handler and its helpers |
| `lib/Registry/FormNote.pm` | The signed note in a form |
| `lib/Registry/DAO/ProgramCatalog.pm` | Programs on sale, moved from `ProgramListing` |
| `lib/Registry/DAO/ThemePage.pm` | A tenant's own pages |

## Review Focus

1. **A person sends a form that is refused, twice.** Each time they see what is wrong beside the field, and everything they typed.
2. **A parent opens the storefront on a phone with no programs on sale, or with filters that match none.** The words must be today's.
3. **A page is loaded, the deploy happens, and the form is sent.** It is accepted, and loses nothing that today's form would keep.
4. **A tenant's name holds `<`, `&`, quotes or `{{`.** It is shown as typed, and nowhere read as Markdown or a value.
5. **A record named in a component's option was renamed or deleted.** Visitors see the rest of the page, with no error.

---

### Task 1: The list of pages

**Files:** Create `t/unit/page-list.t`.

**Produces:** three lists. *Registry's own* (each with a reason) and *not yet converted* together cover every file under `templates/`. *Converted* is every `.md` under the highest-numbered `themes/*/pages`, found by looking on disk. It is empty until task 5, and none of its names may have a file under `templates/`.

- [ ] Write the test: every template is in exactly one of the first two lists; a name in either that has no file fails; *not yet converted* may only shrink. The design's "Which pages" gives what is Registry's own: layouts, error pages, shared pieces, `platform-*`, the terms, app consent, Stripe connection and the page editor.
- [ ] Run it with one template taken out of the lists. Expected: FAIL, naming it. Put it back. Expected: PASS. Commit.

### Task 2: A page's tree to HTML

**Files:** Create `lib/Registry/PageHtml.pm`, `t/unit/page-html.t`.

**Produces:** `Registry::PageHtml->render( $document, \%with )` returns `{ title => $text | undef, html => $bytestream }`. `%with` holds:

- `title_is_shown`: true when the layout prints the title; only then is the first `#` heading left out of `html`
- `errors`: `{ form => [ $text ], fields => { $field_id => $text } }`

- `values`: `{ 'tenant.name' => $text }`
- `lists`: `{ time_zones => [ { value, label } ] }`
- `fields`: `{ $field_id => $current_value }`. One that is there wins over a default in the page, even when blank; one that is missing has no answer yet, and shows the default
- `form`: `sub ( $form_node ) { { action => $url, hidden => \%pairs } }`
- `component`: `sub ( $component_node, $number ) { $bytestream }`, `$number` counting from 1 for each name
- `photo`: `sub ( $name ) { $url }`. No contract lists a photo yet; one without a URL dies.

It knows nothing of Mojolicious controllers or the database.

- [ ] Write `subtest 'ordinary Markdown'`: one case for each node type in `docs/architecture/pages.md`, "The tree", with its exact HTML. Tight and loose lists differ. A heading keeps its level. The first `#` heading is returned as `title`, and is in `html` as the `h1` unless `title_is_shown`; a second one is an `h2`.
- [ ] Write `subtest 'everything is escaped'`. Put `<b>&"'` and `{{x}}` in text, link text, an address, a title, a label, a placeholder, a default, a choice, a button, a value and a current value. Parse the result with `Mojo::DOM`: the only elements are the ones expected, and each text reads back as typed. Compare the number of places with a count in the test.
- [ ] Write `subtest 'every kind of field'`: each of the 14 kinds, with a label tied to it by `for` and `id`, help tied by `aria-describedby`, `required`, limits, choices, a named list, a default, and a current value that wins over the default. A current value that is no longer among the choices is kept as a choice of its own, marked "(current)", so that saving does not change it. Ids hold the form's id, so two forms with a `name` field do not clash.
- [ ] Write `subtest 'errors'`: the list, with class `errors` and `role="alert"`, stands above the first form, or at the top of the page, after a leading `h1`, when the page has no form block. `PageHtml` always prints it, and a component never does. A field's own error is tied to it by `aria-describedby`, with `aria-invalid`; an error for a field the page does not have is still in the list.
- [ ] Write `subtest 'nothing typed is lost'`: 3,000 generated pages with no errors, from the generator in `t/page-format/hostile.t` (move what both need to `t/lib/Test/Registry/PageGenerator.pm`). Every typed word is in the text or an attribute of the HTML.
- [ ] For each: see it fail, implement, see it pass, commit.

### Task 3: Themes and contracts

**Files:** Create `lib/Registry/Theme.pm`, `lib/Registry/Theme/V1.pm`, `lib/Registry/Theme/Component.pm`, `t/unit/theme.t`.

**Produces:**
- `Registry::Theme->version($number)`, dying for one that is not there; `Registry::Theme->newest`, a number.
- `$theme->page($name)`: `{ name, document, contract }` for a shipped page, or undef. Read and checked once per process. A shipped page with an error dies, naming the page and its first error.
- `$theme->contract($name)`; `$theme->component($name)`; `$theme->page_names`.
- A contract is `docs/architecture/pages.md`'s, plus these, which `check` is not given. General components are added to each contract by the theme.
  - `title`; `layout` (`workflow` or `app`); `description`, the line the workflow layout prints under the title.
  - `frame`: `contained`, or `full` for a full-width page with the background and one `landing-page` element around the whole page, as the storefront has today.
  - `data`: code that is given what the step's `prepare_template_data` returned, and returns `{ values, lists, fields }` as task 2 takes them. The handler reads nothing for them from the stash, where a field called `status` or `action` would find something else.
- `Registry::Theme::Component`: `name`, `describe`, `options` (as a contract takes them, with `of => 'location'` or `'program-type'` on a `record`), `roles` (`everyone`, or a list of roles; one without it dies at load), `data( $db, \%options, \%request )`, `template`. `%request` includes `errors` by field and `typed`, the refused answers, so that a component with a form shows both beside its own fields.

- [ ] Write the tests, over a small theme kept in `t/`: a page is found by name; `../` and an absolute path in a name find nothing; a page with an error dies with its name and line; an unknown version dies; asking twice reads the file once; a component whose option type is unknown dies at load.
- [ ] Write `subtest 'every shipped page keeps its contract'`, over every version and page in `themes/`. This is the design's "cannot drift apart" test.
- [ ] Fail, implement, pass, commit.

### Task 4: The `page` handler

**Files:** Create `lib/Registry/Plugin/Pages.pm`, `t/controller/pages.t`. Modify `lib/Registry.pm` (load the plugin after DBTemplates), `lib/Registry/Controller.pm`, `lib/Registry/DAO/Workflow.pm`, `t/security/page-authority-every-handler.t`.

**Consumes:** tasks 2 and 3. **Produces:** `$c->page_for($template_name)`: the page the request's tenant sees, or undef.

- [ ] Write the tests with a page in the test theme:
  - `render( template => $name )` shows it inside the layout its contract names, with the title in `<title>`, the CSRF field in its form, and `stash('errors')` in the list of errors.
  - A `#` heading is seen exactly once in the body: in the `workflow` layout, in `app`, and in a fragment.
  - A frame of `full` gives the background, the full width and one `landing-page` element.
  - An HTMX request gets the fragment without the shell, as an `.ep` page does.
  - A step that refuses a form of a converted page: the page comes back at once, with every typed value in its field, each error beside its field and in the list. With HTMX and without. An `.ep` page still redirects as today.
  - A refused form inside a component: the list is shown once, and the component is given the errors and what was typed.
  - A name with no page still uses its `.ep` file. A stored `templates` row of a converted page's name is not shown, whatever is in it.
  - A page listed in `%PAGE_AUTHORITY` is refused through this handler too.
  - `{{tenant.name}}` is the brand's display name.
- [ ] Implement. `render` passes `handler => 'page'` when `page_for` finds one. The handler takes itself out of the stash, or the layout would be looked up as a page.
- [ ] Make `Workflow->shipped_slug` also true for a slug that has shipped files, in a theme or in `templates/`. Test it with a slug that has a page and no row.
- [ ] Run `t/security`, `t/controller` and `t/unit`. Commit.

### Task 5: The location form

**Files:** Create `themes/1/pages/location-management/location-details.md`, `lib/Registry/FormNote.pm`, `t/unit/form-note.t`. Modify `lib/Registry/Theme/V1.pm`, `lib/Registry/DAO/WorkflowSteps/LocationDetails.pm`, `lib/Registry/Controller/Workflows.pm`, `t/controller/location-management.t`. Delete `templates/location-management/location-details.html.ep`.

**The page:**

````markdown
# {{location.heading}}

``` form location "Continue"
text-input name "Name" required=yes
select time_zone @time_zones label="Time zone" required=yes
text-input street_address "Street"
text-input city "City"
text-input state "State"
text-input postal_code "Postal code"
number-input capacity "Capacity" min=1
```
````

**The contract:** values `tenant.name`, `location.heading` ("New Location" or "Edit Location"); list `time_zones`; form `location` required, with `name` and `time_zone` required and `street_address`, `city`, `state`, `postal_code`, `country`, `unit`, `capacity` optional.

**Produces:** `Registry::FormNote->seal( $secret, { run, page, form, fields } )` returns text, and `->open( $secret, $text )` the same hash or undef.

- [ ] Write `t/unit/form-note.t`: sealed and opened gives the same; one changed character, another secret, nothing, and 100,000 characters each give undef.
- [ ] Write the controller tests first:
  - the existing create flow, unchanged;
  - editing a location with a `country` and a `unit`: both are still stored after saving;
  - **the design's test case:** a page that leaves out the city keeps the stored city; a page that shows the city and is sent with it empty clears it;
  - a note from another run, or none at all, fills in nothing, and the form is still accepted;
  - a location with stored `coordinates` keeps them, with a note and without;
  - a refused edit shows the typed name, city and capacity, and each error beside its field;
  - for a new location the contract's `data` gives no `fields`, so a default in the page is shown;
  - a field that the page did not show but was sent anyway is stored as today.
- [ ] Implement. In `process_workflow_run_step`, before the step runs: open the note; for each optional field of the contract that is not among the note's fields and was not sent, take the current value from `prepare_template_data`. `LocationDetails->prepare_template_data` returns `country` and `unit` too, its `process` keeps the address keys it does not read, and it says which field each error belongs to. The contract's `data` works out `location.heading` from the step's `editing`.
- [ ] Convert the page. Compare old and new in a browser at phone and desktop width, light and dark, and attach the screenshots to the pull request.
- [ ] Move the page to *converted* in task 1's test. Update `t/unit/no-utility-classes.t`, which names the deleted file. Run the workflow's DAO, controller and Playwright tests (`morgan`, `lifecycle`). Commit.

### Task 6: First pull request

- [ ] Document themes, contracts and the `page` handler in `docs/architecture/templates.md` and `pages.md`, whose "Nothing uses the format yet" is no longer true. Say what an admin still cannot do.
- [ ] On production, check that no stored row of the page differs from the shipped file, in any schema. The deploy's own log says so: `registry template import` prints `edited template:` for each that does, and printed none on 2026-12-25. Carry an edit over by hand, or stop.
- [ ] Whole-branch review, full Perl and Chromium suites, pull request, CI, the owner's approval, merge commit, deploy check.

### Task 7: The program catalog

**Files:** Create `lib/Registry/DAO/ProgramCatalog.pm`. Modify `lib/Registry/DAO/WorkflowSteps/ProgramListing.pm`.

**Produces:** `Registry::DAO::ProgramCatalog->for_public( $db, \%filters )` returns today's `grouped_programs`, `programs`, `filter_locations` and `filter_program_types`. `%filters` takes `location` (an id), `program_type` (a slug), `date_from`, `date_to`.

- [ ] Move the query and the filtering out of the step, which calls the new class. No test changes: `t/dao/storefront-*.t` and `t/dao/program-listing-filters.t` prove it. Commit.

### Task 8: The storefront

**Files:** Create `themes/1/pages/tenant-storefront/program-listing.md`, `themes/1/components/{family-home,program-list}.html.ep`, `lib/Registry/Theme/V1/{FamilyHome,ProgramList}.pm`, `t/controller/platform-components.t`. Delete `templates/tenant-storefront/program-listing.html.ep`.

**The page:** ` ``` family-home ` and ` ``` program-list `, nothing else. Layout `app`, frame `full`, title "Programs". Contract: `program-list` required. Without it nobody could register.

**The components:**
- `family-home`: roles `parent` and `student`. No options.
- `program-list`: roles `everyone`. Options `location` (a location's slug) and `program-type` (a program type's slug), each narrowing the list. With `location` set, the location filter is not shown.

- [ ] Write `platform-components.t`: each component seen as a visitor, parent, student, staff member, admin and another tenant's admin. `family-home` gives nothing at all to those it is not for.
- [ ] Write the tests of the options: each narrows the list; an option that names a record that is gone shows nothing in place of the component, and the rest of the page is shown; two `program-list` blocks on a page have different ids and their filters do not change each other.
- [ ] Move the markup into the component templates as it is, inside `<family-home>` and `<program-list>`. The inline styles become classes.
- [ ] `t/controller/tenant-storefront.t`, `student-home.t`, `default-homes.t` and the Playwright storefront, shell and parent tests pass unchanged, or the change is listed with its reason. With JavaScript off, a visitor and a parent see the programs, filter them with the Filter button, and reach `/session-checkout`; the family's panels stay at "Loading…", as today.
- [ ] Compare in a browser, as in task 5: a visitor, a parent, no programs, and a filter that matches none.
- [ ] Update `Tenant::_copy_platform_workflow`'s comment and the tests that name the deleted file. Move the page to *converted*. Commit.

### Task 9: A tenant's own pages

**Changed on 2026-12-26:** `theme_version` and `theme_is_own` are not columns of `registry.tenants`. They are the row of `theme_settings` in the tenant's schema, because a tenant can leave (`docs/decisions/009-a-tenant-can-leave.md`).

**Files:** Create migration `theme-pages`, `lib/Registry/DAO/ThemePage.pm`, `t/dao/theme-page.t`, `t/database/theme-pages.t`. Modify `lib/Registry/DAO/Tenant.pm`, `lib/Registry/Plugin/Pages.pm`.

**The migration** adds, in `registry` and every tenant schema, `theme_pages`: `id`, `page` (text), `source` (text), `base_version` (integer), `saved_by` (uuid of a user), `saved_at`. An index on `(page, saved_at desc)`. It adds to `registry.tenants`: `theme_version` (integer, not null, default 1) and `theme_is_own` (boolean, not null, default false). Follow `metering-events-holder-in-registry` for the loop over schemas. The verify script checks that every tenant schema has the table.

**Produces:**
- `Registry::DAO::ThemePage->save( $db, { page, source, base_version, saved_by } )` returns `{ errors => [...] }` or `{ page => $row }`. It checks the source against the version's contract, and that each record an option names exists. It never updates a row.
- `->current( $db, $page )`, the newest revision; `->revisions( $db, $page )`, newest first.
- `Tenant->create` and `provision` set `theme_version` to `Registry::Theme->newest`.
- `page_for`, when `theme_is_own` is true: the current revision if there is one, else the page of the version it was copied from. A stored page that no longer passes its contract is not shown: the shipped one is, and the log names the tenant, the page and the first error.

- [ ] Write the DAO tests: a page with an error is not saved, and its errors come back; an unknown page is refused; two saves keep both; one tenant never sees another's; a new tenant's schema has an empty table.
- [ ] Write the controller tests: with `theme_is_own` false, a stored page is not shown; with it true, it is; back to false, the shipped one returns and the stored one is kept.
- [ ] Write the security test: a source full of `.ep` tags, saved directly into the table, is shown as text or not at all, and no Perl runs. Break the handler so that it compiles the source, and see the test fail.
- [ ] A stored page is read once per process for each revision, not at each request.
- [ ] Fail, implement, pass, commit.

### Task 10: Second pull request

- [ ] Update the two architecture documents, and the design's "Order".
- [ ] On production, compare the stored `tenant-storefront/program-listing` rows with the shipped file, as in task 6.
- [ ] As task 6: review, suites, pull request, CI, approval, merge, deploy check.

## What this does not do

The editor, previews, making a theme, upgrading, photos, a tenant's styles, and any other page. No tenant can change a page when this ships: the storage is there and tested, and step 4 opens it.
