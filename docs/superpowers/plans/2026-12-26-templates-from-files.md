# Templates come from files only

> **For agentic workers:** run through crochet, as milestone `templates-from-files`. Steps use checkbox (`- [ ]`) syntax.

**Goal:** no text stored in the database is ever compiled as Perl.

**Why now:** step 9 of the [Markdown pages design](../specs/2026-12-23-markdown-pages-design.md), brought forward by perigrin on 2026-12-26. It was last because "nothing needs to run Perl from a database row" once pages are converted. That is true already: every stored template is a copy of a shipped file.

**What a person sees change:** "Templates" goes from the Site menu and the platform home, and `/template-editor` is not found. No page looks different.

**What is given up:** the platform operator can no longer change a page without a deploy.

## Facts this rests on (2026-12-26)

- `Mojolicious::Plugin::DBTemplates` puts a stored row in place of a file of its name, and compiles it. `Registry::Controller::render` has a second path, for the template linked to a step. No caller was found that reaches it.
- Production's last deploy named no `edited template:`. So each stored row says what its file says, and none is without a file.
- Emails do not use the `templates` table. `message_templates` is another table and stays.
- No workflow YAML names a `template:`.
- `run:template-editor` is in Solo's set of rights, and tenants hold copies of the workflow.
- The `templates` table is also read or written by: `Workflow->shipped_slug`, `Registry::WorkflowDivergence`, tenant health ("no templates imported"), `Tenant->_drop_workflow_copy` and `_copy_platform_workflow`, `CreateWorkflow`, `copy_workflow` and `clone_schema` in SQL, `registry template`, `registry workflow show`, `docker-entrypoint.sh` and CI.

## Global Constraints

- 100% of tests pass; none skipped. No mocks of Registry's own code. No SQL outside `lib/Registry/DAO`.
- Expand, then contract: the release still serving reads `templates` while the new one deploys, so the first pull request leaves the table, its rows and `workflow_steps.template_id` alone.
- **Forward only** (perigrin, 2026-12-26: "We don't want to go back a release in this case"). A fault is mended by the next release. Nothing is built, kept or rehearsed for going back. The migration still has a revert script, because `t/database/revert-round-trip.t` runs every one.
- "Tenants", never "studios". The repository is public.

## Review Focus

1. A stored row, in registry's or a tenant's schema, with the name of a page, a layout, a partial, or of nothing shipped: its text is not run.
2. A workflow a tenant made with the builder, whose step is linked to a stored template: what does its page show today, and after?
3. The platform's landing page and a tenant's storefront, which once had different stored rows: both look as they do now.
4. A tenant that is provisioned after the change, with the `templates` table full, empty or gone: every page works, and its health has no problem.
5. A run of `template-editor` that is open when the release deploys, and the old addresses `/template-editor` and `/admin/templates`: not found, and never an error.

## Pull request 1: stop reading

### Task 1: Render from files

**Files:** delete `lib/Mojolicious/Plugin/DBTemplates.pm`, `t/dao/db-template-renderer.t`; modify `lib/Registry.pm:228`, `lib/Registry/Controller.pm`, `lib/Registry/DAO/WorkflowStep.pm` (`template`); create `t/security/stored-templates-never-run.t`; modify the tests that change a page through a stored row.

- [ ] First compare: render every shipped template name with the plugin and without it, on a database that was imported from files, and see the same source chosen each time.
- [ ] Write `stored-templates-never-run.t`: rows that hold `<%= 7 * 191 %>`, under each kind of name in Review Focus 1, in both schemas, and one linked to a step. No page shows `1337`. It fails today.
- [ ] Remove the plugin, the second path in `render`, and `WorkflowStep->template`. `render` keeps `page_for` for names.
- [ ] A step with no file and no page answers as an unknown page does, not with a 500.

### Task 2: Remove the editor

**Files:** delete `workflows/template-editor.yaml`, `lib/Registry/DAO/WorkflowSteps/TemplateEditor.pm`, `templates/template-editor/`, `t/controller/template-editor.t`, `t/security/template-editor-platform-only.t`; modify `workflows/admin-dashboard.yml`, `templates/platform-dashboard/index.html.ep`, `lib/Registry.pm:1512-1514`, the step class allowlist, the page lists; create migration `retire-template-editor`.

- [ ] The migration deletes the stored workflow, its steps and runs in registry and each tenant, and its entry in each stored home menu, in each schema: `continuation_id` to its runs set to null, then its runs, steps and row, only where `authored_by = 'registry'`. It deletes no `templates` row, because the release still serving reads them. Its verify script checks every schema and menu. It leaves the run right in Solo's set, where it grants nothing; the next Solo version leaves it out.
- [ ] Test that the reconciliation at start does not bring the workflow back, and that an open run and both old addresses are not found.

### Task 3: Stop writing and counting stored templates

**Files:** delete `lib/Registry/Command/template.pm`, `t/dao/template-*.t`; reduce `lib/Registry/DAO/Template.pm` to nothing or delete it; modify `docker-entrypoint.sh`, `.github/workflows/ci.yml`, `lib/Registry/DAO/{Workflow,Tenant}.pm`, `CreateWorkflow.pm`, `lib/Registry/Command/workflow.pm`, `lib/Registry/WorkflowDivergence.pm`, `t/deploy/entrypoint.t`.

- [ ] `shipped_slug` reads shipped files and registry's workflows only.
- [ ] Health does not ask for templates. A comparison of a tenant's workflow with the platform's does not look at template text.
- [ ] `copy_workflow` stays as it is until pull request 2, so a new tenant may still get rows that nothing reads. No Perl code names the table any more: test that the application provisions a tenant, is healthy and shows its pages on a database without it. `WorkflowStep` keeps its `template_id` field until pull request 2.
- [ ] Documents: `docs/architecture/templates.md`, `docs/architecture/pages.md` (step 2 of converting a page goes), `CLAUDE.md`, `CONTRIBUTING.md`, the design's step 9, `docs/specs/template-editor-workflow.md` marked as history.

### Task 4: Ship it

- [ ] Read the last deploy's log for `edited template:` **before** merging. A row named there is an edit someone made: stop and ask.
- [ ] Whole suites, a review of the whole branch, one pull request, CI, perigrin's approval, merge. After the deploy: the landing page, a sign-in page and the platform home load, and the log has no "template not found".

## Pull request 2, in a later release: drop the table

One migration, with `-- contract: retire-template-editor`: drop `workflow_steps.template_id` and `templates` in every schema, and take them out of `copy_workflow`, `clone_schema` and the test schema. It waits only until pull request 1 is live, so that no release still serving reads the table.
