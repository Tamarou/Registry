# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

See [CONTRIBUTING.md](CONTRIBUTING.md) for full development setup, coding conventions, and contribution workflow. See [docs/design-system.md](docs/design-system.md) for the vaporwave design system -- all templates must use design system classes and CSS custom properties, never Tailwind-style utility classes.

## Commands

### Development
```bash
# Start development server with auto-reload
make dev-server  # or: carton exec morbo ./registry

# Run the full test suite
make test

# Run a specific test file
carton exec prove -lv t/dao/workflows.t

# Reset database (drop, create, deploy schema, import data)
make reset

# Deploy database migrations only
carton exec sqitch deploy

# Import workflows
carton exec ./registry workflow import registry
```

## Test Requirements

**CRITICAL: 100% Test Pass Rate Required**

Registry maintains a 100% test pass rate across all test suites. This is a strict requirement:

- **ALL tests must pass before any PR can be merged**
- **NO failing tests are acceptable** - even cosmetic or "minor" failures block merges
- **NO TODO/skip tests without explicit approval** from perigrin
- If tests fail due to your changes, you MUST fix them before the work is considered complete
- The CI system enforces this requirement automatically

Current test coverage includes:
- Unit tests: `t/dao/` (18/18 passing)
- Controller tests: `t/controller/` (26/26 passing) 
- Integration tests: `t/integration/` (20/20 passing)
- Security tests: `t/security/` (comprehensive input validation)
- End-to-end tests: `t/e2e/` (complete user journeys)

**Test execution must be pristine** - no warnings, errors, or unexpected output.

### Docker Development
```bash
docker-compose up  # Start all services
```

## Architecture Overview

Registry is a Perl-based web application for managing after-school programs and educational events, built with:
- **Mojolicious** web framework
- **PostgreSQL** database with **Mojo::Pg** ORM
- **HTMX** for dynamic frontend interactions
- **Object::Pad** for modern OOP with feature classes

### Core Concepts

1. **Workflows**: The backbone of Registry. All processes (registrations, event creation, etc.) are implemented as workflows with steps:
   - Defined in YAML files under `workflows/`
   - Each step can have custom logic via specialized classes in `lib/Registry/DAO/WorkflowSteps/`
   - Workflows support continuations for multi-session processes
   - Steps include: forms, redirects, decisions, conditions, and custom actions

2. **Multi-Tenant Architecture**: Schema-based isolation for different organizations

3. **Outcome Definitions**: JSON Schema-based form definitions that integrate with workflows

4. **MVC Structure**:
   - Controllers: `lib/Registry/Controller/` - Handle HTTP requests
   - DAOs: `lib/Registry/DAO/` - Data access and business logic
   - Templates: `templates/` - HTML templates with HTMX integration

### Key Patterns

- **Feature Classes**: All DAOs and Controllers use Object::Pad with the following structure
```perl
use 5.34.0;
use experimental 'signatures';
use Object::Pad;
class Foo :isa(Bar) {
    field $name :param :reader = 'default';

    method update_name($new) { $name = $new }
}
````
- **No SQL outside the DAO**: SQL lives only under `lib/Registry/DAO/` (DAO classes, workflow step classes) and `lib/Registry/DAO.pm`. Controllers, jobs, commands, plugins, `lib/Registry/PriceOps/*` and `Registry.pm` call DAO methods and never call `->query/select/insert/update/delete` on a database handle; `t/unit/no-sql-outside-dao.t` enforces this, and its allowlist of older calls may only shrink.
- **Database Migrations**: Managed via Sqitch (see `sql/` directory)
- **Expand, then contract**: a migration only adds (tables, nullable or defaulted columns, functions, indexes, backfills), because the release still serving runs against the new schema while the new one deploys. Dropping, renaming, retyping or newly requiring what old code uses ships in a later PR, with a `-- contract: <expand change>` line naming an expand change already on main. `t/database/migrations-expand-only.t` enforces this. Verify scripts check the data a change leaves, not just its structure: `sqitch.conf` sets `deploy.verify`, so a failing verify stops the deploy.
- **Test Structure**:
  - Unit tests for DAOs in `t/dao/`
  - Controller tests in `t/controller/`
  - User journey tests in `t/user-journeys/`
  - **Test-only infrastructure belongs in `t/lib/` files** - NEVER add test-specific methods or infrastructure to core production classes. Test helpers, mocks, and specialized test infrastructure should be isolated in the test directory structure.
- **Scripts come from files**: scripts go in `public/js/`, one file per behaviour in `public/js/pages/`, loaded with `<script src="<%= static_url %>/js/pages/NAME.js"></script>` and given their data in `data-*` attributes. No inline script, event attribute, `javascript:` link or `hx-on`: the browser refuses them, and `t/unit/no-inline-scripts.t` fails. The static site deploys on its own, so a page that must not break gets its new script file in an earlier release.
- **What Claude may do**: A tenant's admin can connect Claude (`/mcp`). Every new step class states a `CONNECTOR` constant, and `t/security/connector-stops.t` lists it; without one the step is closed to Claude. On a page that is open, whatever shows a child, a family or a payer goes inside `<%= private_details begin %> ... <% end %>`, which writes an empty `data-private` element for Claude and the block itself for a person. See `docs/architecture/workflows.md`.
- **Template Extension**: Every page renders in the shell, `layouts/app` (`% layout 'app'`). Workflow steps and landing pages take `extends 'layouts/workflow'`, which itself extends `layouts/app` and adds the workflow heading, progress and `data-layout="workflow"`. Under HTMX (`HX-Request: true`, not boosted) both `layout` and `extends` are skipped, so a step answers with its fragment alone.
- **Pages in Markdown**: a page with a file in `themes/<version>/pages/` is Markdown, checked against its contract (`lib/Registry/Theme.pm`) and shown by `lib/Registry/Plugin/Pages.pm` in place of any `.ep` template of its name. Write new pages this way; `docs/architecture/pages.md` describes the format, themes, contracts and how to convert a page. A tenant's own pages are in `theme_pages` of its schema, read and saved only through `Registry::DAO::ThemePage`. Its `save_p` stores a page, and only the page editor's step (`Registry::DAO::WorkflowSteps::PageEditor`) calls it. Read a text from a browser through `Registry::PageReader` before anything else reads it. A contract needs `describe`, what the editor tells an admin of the page, and with `data` also `example`, what the step would prepare for nobody real; a platform web component for some roles only needs `example` too. A preview (`Registry::Controller::PagePreview`) shows these, and never a real person (`t/security/preview-shows-nobody.t`). `docs/guides/editing-pages.md` is the guide for the admin who edits; its bold words must be those of the screens (`t/unit/editing-guide.t`).
- **A tenant can leave**: what a tenant made or chose is kept in its own schema, not in a shared table of `registry` (`docs/decisions/009-a-tenant-can-leave.md`; `t/database/tenant-data-is-in-its-schema.t`).

### Important Notes

- **Pre-Alpha System**: Registry is pre-alpha with no users yet. Do NOT worry about backwards compatibility of code unless explicitly told otherwise; the database schema is the exception (see Expand, then contract). Make the best technical decisions for the current codebase.
- **100% Test Pass Rate**: ALL tests must pass at 100% before any code changes are considered complete. This is non-negotiable.
- **Test Infrastructure Isolation**: Test-only infrastructure must be isolated in `t/lib/` files, never in core production classes. For example, workflow testing should use the real `Registry::WorkflowProcessor` or individual workflow step classes, not fake compatibility layers in production code.
- When modifying workflows, remember to re-import them with the workflow import command
- The workflow processor (`lib/Registry/Utility/WorkflowProcessor.pm`) handles workflow execution
- Custom workflow steps must inherit from base step classes and implement required methods
- HTMX attributes are used extensively for dynamic behavior without full page reloads
- **Workflow Testing**: Use the real production interfaces for testing workflows:
  - **Integration tests**: `Registry::WorkflowProcessor->new_run($workflow, $data)`
  - **Unit tests**: Individual workflow step classes like `Registry::DAO::WorkflowSteps::AccountCheck->process($db, $form_data)`
  - **Reference pattern**: See `t/dao/payment-workflow-step.t` for proper workflow testing approach

## Production Features

Registry is production-ready with comprehensive implementations for:

### Core Functionality
- **Multi-child registration**: Complete family enrollment workflows
- **Waitlist management**: Automated progression with email notifications  
- **Payment processing**: Stripe integration with Minion background jobs
- **Admin dashboards**: Program management, enrollment tracking, financial reporting
- **Parent dashboards**: Child status, attendance, messaging, payment history
- **Staff management**: Role-based access for instructors and administrators

### Security & Performance
- **Input validation**: Comprehensive security tests for SQL injection and XSS prevention
- **Database optimization**: Production-ready indexes and query optimization
- **Error handling**: User-friendly error messages with proper loading states
- **Background processing**: Automated email notifications and waitlist management
- **Mobile responsive**: Full mobile experience with HTMX interactions

### Testing Coverage
- **End-to-end tests**: Complete user journey validation (`t/e2e/`)
- **Security audits**: Input validation and attack prevention (`t/security/`)
- **User story tests**: Persona-based validation (`t/user-journeys/`)
- **Integration tests**: Workflow and payment processing validation

See README.md for complete production deployment checklist and configuration details.

## Perl Development

<!-- Backend: pvm -->

The `perl-development` plugin has the skills for this section. `.claude/settings.json` turns it on; if it is missing, run `claude plugin install perl-development@perigrin-marketplace`. Its toolchain commands are in `perl-development:using-pvm`.

### Version Detection

`.perl-version` says 5.42.0, so before writing Perl, read `perl-development:writing-perl-5-42`. When that file changes, take the skill of the new version (`perl-development:detect-version` has the list).

### Where Registry Differs From The Skills

- **Classes use Object::Pad**, not the native `class` feature: `use Object::Pad;` and `class Foo :isa(Bar) { ... }`, as under Key Patterns above. Registry needs it: an Object::Pad class can inherit from a class of blessed hashes, such as `Mojolicious::Controller`, and a native class cannot.
- **Tests use `Test::More`** and `Test::Mojo`. Do not move them to Test2.

For the rest, follow the file you are in, and change no other line only for its style.
