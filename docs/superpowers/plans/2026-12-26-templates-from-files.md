# Templates come from files only

> **For agentic workers:** run through crochet, as milestone `templates-from-files`. Steps use checkbox (`- [ ]`) syntax.

**Goal:** no text stored in the database is ever compiled as Perl.

**Why now:** step 9 of the [Markdown pages design](../specs/2026-12-23-markdown-pages-design.md), brought forward by perigrin on 2026-12-26. It was last because "nothing needs to run Perl from a database row" once pages are converted. That is true already: every stored template is a copy of a shipped file.

**What a person sees change:** "Templates" goes from the Site menu and the platform home, and `/template-editor` is not found. No page looks different.

**What is given up:** the platform operator can no longer change a page without a deploy.

## Facts this rests on (2026-12-26)

- `Mojolicious::Plugin::DBTemplates` puts a stored row in place of a file of its name, and compiles it. `Registry::Controller::render` has a second path, for the template linked to a step. No caller was found that reaches it. Tried on 2026-12-26: for all 167 shipped names, in registry and two tenants, the same source is compiled with the plugin and without it. Nothing else compiles stored text.
- Production's last deploy named no `edited template:`. So each stored row then said what its file says. An edit saved since is not in that log; only the platform's operator can make one.
- Emails do not use the `templates` table. `message_templates` is another table and stays.
- No workflow YAML names a `template:`.
- `run:template-editor` is in Solo's set of rights, and tenants hold copies of the workflow.
- The `templates` table is also read or written by: `Workflow->shipped_slug`, `Registry::WorkflowDivergence`, tenant health ("no templates imported"), `Tenant->_drop_workflow_copy` and `_copy_platform_workflow`, `CreateWorkflow`, `copy_workflow` in SQL, `registry template`, `registry workflow show`, `docker-entrypoint.sh` and CI.

## Global Constraints

- 100% of tests pass; none skipped. No mocks of Registry's own code. No SQL outside `lib/Registry/DAO`.
- Expand, then contract: the release still serving reads `templates` while the new one deploys, so the first pull request leaves the table, its rows and `workflow_steps.template_id` alone.
- **Forward only** (perigrin, 2026-12-26: "We don't want to go back a release in this case"). A fault is mended by the next release. Nothing is built, kept or rehearsed for going back. The migration still has a revert script, because `t/database/revert-round-trip.t` runs every one.
- "Tenants", never "studios". The repository is public.

## Review Focus

1. A stored row, in registry's or a tenant's schema, with the name of a page, a layout, a partial, or of nothing shipped: its text is not run.
2. A workflow a tenant made with the builder, whose step is linked to a stored template: its page answers 500 today, because pages are found by name, and still does. Pages for such workflows are step 7 of the design.
3. The platform's landing page and a tenant's storefront, which once had different stored rows: both look as they do now.
4. A tenant that is provisioned after the change, with the `templates` table full, empty or gone: every page works, and its health has no problem.
5. A run of `template-editor` that is open when the release deploys, and the old addresses `/template-editor` and `/admin/templates`: not found, and never an error.

## Pull request 1: stop reading

### Task 1: Remove the editor

**Files:** delete `workflows/template-editor.yaml`, `lib/Registry/DAO/WorkflowSteps/TemplateEditor.pm`, `templates/template-editor/`, `t/controller/template-editor.t`, `t/security/template-editor-platform-only.t`; modify `workflows/admin-dashboard.yml`, `templates/platform-dashboard/index.html.ep`, `lib/Registry.pm:1512-1514`, the step class allowlist, the page lists; create migration `retire-template-editor`.

- [ ] The migration deletes the stored workflow, its steps and runs in registry and each tenant, and its entry in each stored home menu, in each schema: `continuation_id` to its runs set to null, then its runs, steps and row, only where `authored_by = 'registry'`. It deletes no `templates` row, because the release still serving reads them. Its verify script checks every schema and menu. It leaves the run right in Solo's set, where it grants nothing; the next Solo version leaves it out.
- [ ] `t/database/admin-dashboard-home.t` and `t/dao/workflow-roles-data.t` compare old migrations with today's YAML. They must still prove what their migration did. These open the editor and change too: `controller/default-homes.t`, `confirm-actions.t`, `htmx-integration.t`, `user-journeys/jordan/01-admin-dashboard.t`, `security/every-page-is-reached.t`, `playwright/jordan.spec.js`.
- [ ] Test that the reconciliation at start does not bring the workflow back, and that an open run and both old addresses are not found.

### Task 2: Render from files

**Files:** delete `lib/Mojolicious/Plugin/DBTemplates.pm`, `t/dao/db-template-renderer.t`; modify `lib/Registry.pm:228`, `lib/Registry/Controller.pm`, `lib/Registry/DAO/WorkflowStep.pm` (`template`); create `t/security/stored-templates-never-run.t`; modify the tests that change a page through a stored row.

- [ ] Write `stored-templates-never-run.t`: rows that hold `<%= 7 * 191 %>`, under each kind of name in Review Focus 1, in both schemas, and one linked to a step. No page shows `1337`. To see it fail first, put the name in registry's schema too and call the renderer's `warmup` after the insert, because the plugin serves only names it has indexed there.
- [ ] Remove the plugin, the second path in `render`, and `WorkflowStep->template`. `render` keeps `page_for` for names.
- [ ] These tests change a page through a stored row and need another way to prove the same: `controller/pages.t`, `controller/registry-storefront.t:58`, `controller/registry-landing-page.t`, `integration/utf8-encoding.t` (a UTF-8 file in a test folder), `security/tenant-authored-slug-gains-nothing.t` (keep its rows, and assert that they are ignored). Drop the plugin from the allowlist in `unit/no-sql-outside-dao.t`.
- [ ] Correct the comments that name the plugin: `Registry.pm:230` and `:1205`, `Controller.pm`, `Plugin/Pages.pm`.

### Task 3: Stop writing and counting stored templates

**Files:** delete `lib/Registry/Command/template.pm`, `t/dao/template-*.t`; reduce `lib/Registry/DAO/Template.pm` to nothing or delete it; modify `docker-entrypoint.sh`, `.github/workflows/ci.yml`, `lib/Registry/DAO/{Workflow,Tenant}.pm`, `CreateWorkflow.pm`, `lib/Registry.pm` (`import_templates`, `:1199`, `:1858`), `Makefile:52`, `lib/Registry/Command/workflow.pm`, `lib/Registry/WorkflowDivergence.pm`, `t/deploy/entrypoint.t`, `t/lib/Test/Registry/PageAuthority.pm`, the `t/playwright/*.pl` set-up scripts and every other file under `t/` that names what is gone (29, by `git grep`).

- [ ] `shipped_slug` reads shipped files and registry's workflows only.
- [ ] Health does not ask for templates. A comparison of a tenant's workflow with the platform's does not look at template text.
- [ ] A migration `copy-workflow-without-templates` replaces `copy_workflow`, in registry and in each tenant's schema, with one that copies no template and links no step to one. It drops nothing; the release still serving shows such a step from its file. Without this, taking `templates` out of `_drop_workflow_copy` makes replacing a tenant's copy die on `templates_name_key`, and provisioning would still need the table.
- [ ] No Perl code names the table any more. Test on a database without it, whose registry steps **are linked** to a template as production's are: the application provisions a tenant, replaces its copy of a workflow, is healthy and shows its pages. `WorkflowStep` keeps its `template_id` field until pull request 2.
- [ ] `t/database/shell-precheck.t` uses the removed class. It must still prove what its migration did.
- [ ] Documents: `docs/architecture/workflows.md`, `docs/guides/tenant-navigation-and-brand.md`, `docs/operations/platform-tenant-bootstrap.md`, `docs/decisions/001` (a note), `docs/architecture/templates.md`, `docs/architecture/pages.md` (step 2 of converting a page goes), `CLAUDE.md`, `CONTRIBUTING.md`, the design's step 9, `docs/specs/template-editor-workflow.md` marked as history.

### Task 4: Ship it

- [ ] **Before** merging, read the last deploy's log for `edited template:`, and the log since then for a POST to `/template-editor`. Either means that someone made an edit: stop and ask perigrin.
- [ ] Whole suites, a review of the whole branch, one pull request, CI, perigrin's approval, merge. After the deploy: the landing page, a sign-in page and the platform home load, and the log has no "template not found".

## Pull request 2, in a later release: drop the table

One migration, with `-- contract: retire-template-editor`: drop `workflow_steps.template_id` and `templates` in every schema, and take them out of `WorkflowStep` and the test schema. `clone_schema` does not name them. Ten older verify scripts and some revert scripts read the table and need a guard. It waits only until pull request 1 is live, so that no release still serving reads the table.
