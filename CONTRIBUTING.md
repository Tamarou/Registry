# Contributing to Registry

Thank you for your interest in contributing to Registry! This document provides guidelines and instructions for setting up a development environment and contributing to the project.

## Table of Contents

- [Development Environment Setup](#development-environment-setup)
- [Project Architecture](#project-architecture)
- [Development Workflow](#development-workflow)
- [Testing](#testing)
- [Code Style](#code-style)
- [Submitting Changes](#submitting-changes)
- [Getting Help](#getting-help)

## Development Environment Setup

### Prerequisites

**Required:**
- Perl 5.42.0 or later
- PostgreSQL 12+ 
- Git
- cpanm (Perl package manager)

**Optional but Recommended:**
- Docker and Docker Compose (for containerized development)
- carton (Perl dependency manager)
- plenv or perlbrew (Perl version management)

### Quick Start with Docker

The fastest way to get started is using Docker:

```bash
# Clone the repository
git clone https://github.com/perigrin/Registry.git
cd Registry

# Start development environment
docker-compose up -d

# The application will be available at http://localhost:3000
```

### Manual Setup

#### 1. Install System Dependencies

**Ubuntu/Debian:**
```bash
sudo apt-get update
sudo apt-get install -y \
    postgresql postgresql-contrib \
    libpq-dev \
    libcmark-dev \
    build-essential \
    libargon2-dev \
    pkg-config \
    curl \
    git
```

**macOS:**
```bash
brew install postgresql libpq libargon2 pkg-config cmark
```

#### 2. Install Perl Dependencies

```bash
# Install carton (recommended)
cpanm Carton

# Install project dependencies
carton install
```

#### 3. Database Setup

```bash
# Start PostgreSQL service
sudo systemctl start postgresql  # Linux
brew services start postgresql   # macOS

# Create database and user
sudo -u postgres psql -c "CREATE DATABASE registry;"
sudo -u postgres psql -c "CREATE USER registry_user WITH PASSWORD 'password';"
sudo -u postgres psql -c "GRANT ALL PRIVILEGES ON DATABASE registry TO registry_user;"

# Set database URL
export DB_URL="postgresql://registry_user:password@localhost/registry"

# Deploy database schema
carton exec sqitch deploy

# Import initial data
carton exec ./registry workflow import registry

# Report, read-only, how each tenant's workflow copies differ from registry's
carton exec ./registry workflow divergence registry
```

#### 4. Environment Configuration

Create a `.env` file (or set environment variables):

```bash
# Database
DB_URL=postgresql://registry_user:password@localhost/registry

# Application
MOJO_MODE=development
MOJO_SECRET=your-secret-key-for-development

# Optional: Stripe (for payment testing)
STRIPE_PUBLISHABLE_KEY=pk_test_...
STRIPE_SECRET_KEY=sk_test_...
STRIPE_WEBHOOK_SECRET=whsec_...
# The Connect endpoint's own signing secret (required in production)
STRIPE_CONNECT_WEBHOOK_SECRET=whsec_...

# Email (for testing)
EMAIL_FROM=dev@localhost
SUPPORT_EMAIL=support@localhost
```

#### 5. Start Development Server

```bash
# Start with auto-reload
carton exec morbo ./registry

# Or use the make target
make dev-server

# Application available at http://localhost:3000
```

### Development Tools

#### Essential Commands

```bash
# Run all tests
make test

# Run specific test
carton exec prove -lv t/dao/workflows.t

# Reset database (useful during development)
make reset

# Deploy only database migrations
carton exec sqitch deploy

# Start background job worker
carton exec ./registry minion worker

# Check application routes
carton exec ./registry routes
```

#### Code Quality Tools

```bash
# Check Perl syntax
perl -c lib/Registry.pm

# Run perltidy (if installed)
perltidy lib/Registry.pm

# Check test coverage (if Devel::Cover installed)
cover -test
```

## Project Architecture

Registry is built using modern Perl practices:

### Core Technologies
- **Framework**: Mojolicious web framework
- **Database**: PostgreSQL with Mojo::Pg ORM
- **Frontend**: HTMX for dynamic interactions
- **OOP**: Object::Pad for modern Perl classes
- **Jobs**: Minion for background processing
- **Migrations**: Sqitch for database versioning

### Directory Structure

```
Registry/
├── lib/Registry/           # Application code
│   ├── Controller/         # Web request handlers
│   ├── DAO/               # Data access objects
│   │   └── WorkflowSteps/ # Custom workflow step logic
│   └── Job/               # Background job processors
├── templates/             # HTML templates (Embedded Perl)
├── workflows/             # YAML workflow definitions
├── schemas/               # JSON Schema definitions
├── sql/                   # Database migrations (Sqitch)
├── t/                     # Test suite
│   ├── dao/              # Data layer tests
│   ├── controller/       # Web layer tests
│   ├── user-journeys/    # End-to-end scenarios
│   └── security/         # Security tests
└── public/               # Static assets (CSS, JS, images)
```

### Key Concepts

**Workflows**: The backbone of Registry. All user processes (registrations, event creation, etc.) are implemented as multi-step workflows defined in YAML files.

**Multi-Tenancy**: Schema-based isolation allows multiple organizations to use the same application instance.

**Outcome Definitions**: JSON Schema-based form definitions that integrate with workflows for custom data collection.

### Decisions and Assessments

Architecture decisions are recorded in `docs/decisions/`. A decision is accepted through an assessment, whose minute is kept in `docs/assessments/`:

- [ADR 008 assessment](docs/assessments/008-tenant-driven-navigation-and-brand.md): tenant-configured navigation and brand, accepted 2026-12-14.
- [ADR 008 plan assessment (milestone `tenant-nav-and-brand`)](docs/assessments/tenant-nav-and-brand.md): the implementation plan for ADR 008, accepted 2026-12-15.
- [Browser protection plan assessment](docs/assessments/browser-protection-plan.md): step 1 of the Markdown pages design, accepted 2026-12-23.
- [Page parser plan assessment](docs/assessments/page-parser.md): step 2 of the Markdown pages design, accepted 2026-12-24.
- [Page rendering plan assessment](docs/assessments/page-rendering.md): step 3 of the Markdown pages design, accepted 2026-12-25.
- [Page editor plan assessment](docs/assessments/page-editor.md): step 4 of the Markdown pages design, accepted 2026-12-27.
- [Templates from files plan assessment](docs/assessments/templates-from-files.md): step 9 of the Markdown pages design, brought forward, accepted 2026-12-26.
- [Connector plan assessment](docs/assessments/connector-runs-workflows.md): the Claude connector reads and runs workflows (#576), four milestones, accepted 2026-12-28.

## Development Workflow

### 1. Feature Development

```bash
# Create feature branch
git checkout -b feature/your-feature-name

# Make your changes
# ... edit code ...

# Run tests
make test

# Commit changes
git add .
git commit -m "feat: add your feature description"

# Push to GitHub
git push origin feature/your-feature-name
```

### 2. Database Changes

When adding database changes:

```bash
# Create new migration
carton exec sqitch add your-migration-name

# Edit the migration files:
# - sql/deploy/your-migration-name.sql (schema changes)
# - sql/revert/your-migration-name.sql (rollback changes)
# - sql/verify/your-migration-name.sql (verification)

# Deploy locally
carton exec sqitch deploy

# Test migration
carton exec sqitch revert
carton exec sqitch deploy
```

Then register the change with the revert harness: append its name to `@CHANGES`
in `t/database/revert-round-trip.t`, in `sql/sqitch.plan` order, in the same
commit that appends to the plan. The harness deploys each listed change, reverts
it, and diffs `pg_dump --schema-only` either side, so an unregistered revert
script is never exercised.

Skipping the append is silent -- the suite still prints `All tests successful`
and only the test count moves, so read the count.

One exclusion: a data-only change is invisible to a schema dump, so listing it
buys an assertion that cannot fail. Keep it off `@CHANGES` and give it its own
round-trip test; `t/database/retire-registry-plus-plan.t` is the worked example.

#### Expand, then contract

Render boots a new release and runs `sqitch deploy` while the old release is
still serving, and if the new boot is refused the old release keeps serving
against the new schema. So every migration must leave the schema usable by the
code already running:

- **Expand** (any PR): add tables, columns that are nullable or have a default,
  functions, indexes and constraints existing rows and old writes satisfy;
  backfill data; change a function body without changing its signature or what
  old callers get back.
- **Contract** (a later PR): drop or rename a table, column, view, type, schema,
  sequence or function; change a column's type; make a column NOT NULL with no
  default. Ship it once main already holds the expand change and no released
  code reads the old shape, and say so on the migration's own line:

  ```sql
  -- contract: the-expand-change-it-follows
  ```

`t/database/migrations-expand-only.t` reads every `sql/deploy` file that is not
on `origin/main` yet: one that contracts without that line, or names an expand
change main does not hold, fails. It matches statements, so a function whose
meaning changes under the same signature is review's to catch.

The verify script checks what the change leaves behind, not only that its
tables and columns exist: `sqitch.conf` sets `deploy.verify`, so a verify that
raises stops the deploy before the new release serves. `sql/verify/own-workflow-run-rights.sql`
is the worked example.

### 3. Adding New Workflow Steps

```bash
# Create new workflow step class
# lib/Registry/DAO/WorkflowSteps/YourNewStep.pm

# Follow the pattern:
use 5.42.0;

use Object::Pad;

class Registry::DAO::WorkflowSteps::YourNewStep :isa(Registry::DAO::WorkflowStep) {
    method process ($db, $form_data) {
        # Your logic here
        return { next_step => 'next-step-id' };
    }
}

# Create the step's page, named after the workflow and the step
# themes/1/pages/<workflow-slug>/<step-slug>.md
# and its contract in lib/Registry/Theme/V1.pm, without which the application
# does not start (docs/architecture/pages.md, "A contract in a theme")

# Add tests
# t/dao/workflow-steps/your-new-step.t
```

A step class must live under `lib/Registry/DAO/WorkflowSteps/` (or be `Registry::DAO::WorkflowStep` itself): the server-side allowlist (`Registry::WorkflowStepClasses`) refuses to store any other class name, including test-only classes in `t/lib`. A test that needs a custom step builds the object directly rather than storing its class (see `t/controller/workflow-run-isolation.t`).

Every new workflow YAML declares who may run it: `roles: [...]` (a non-empty list of `parent`, `student`, `staff`, `admin`), or `public: true` if anyone may walk into it, never both (see "Roles and the Public Mark" in `docs/architecture/workflows.md`). The gate reads that entry from the tenant's own row and refuses a workflow with neither: `t/security/workflow-roles-cover-every-workflow.t` fails for one. Changing an existing workflow's `roles` or `public` ships a migration that updates registry and every tenant schema, since import never updates an existing row: `t/dao/workflow-roles-data.t` fails for a YAML whose entry no migration carried.

A migration that narrows stored data and keeps rows already in the narrow state must record, in its own deploy, which rows it moved, or its revert cannot tell them apart: a row it narrowed and one that was narrow already are the same data afterwards, and no later change can recover the difference. `program-creation-admin-only` recorded nothing, so its revert widens every `[admin]` copy of `program-creation`, a tenant's own restriction included; its revert script's header says how to restore those by hand.

## Testing

Registry has comprehensive test coverage across multiple layers:

### Test Categories

- **Unit Tests**: `t/dao/` - Data access object tests
- **Controller Tests**: `t/controller/` - Web request handler tests  
- **Integration Tests**: `t/integration/` - Cross-component tests
- **User Journey Tests**: `t/user-journeys/` - End-to-end scenarios
- **Security Tests**: `t/security/` - Input validation and attack prevention

### Running Tests

```bash
# All tests
make test

# Specific test file
carton exec prove -lv t/dao/workflows.t

# Test with coverage (if Devel::Cover installed)
cover -test -report html_basic

# Security tests only
carton exec prove -lr t/security/

# User journey tests
carton exec prove -lr t/user-journeys/
```

### Writing Tests

Follow existing test patterns:

```perl
use 5.42.0;
use Test::More;
use Test::Mojo;
use lib 't/lib';
use Test::Registry::DB;

# Set up test database
Test::Registry::DB::new_test_db(__PACKAGE__);

# Your test code here
subtest 'Test description' => sub {
    # Test implementation
};

done_testing;
```

A test that charges money states its platform terms through `Test::Registry::PricingProbe` (t/lib), e.g. `give_tenant_terms($db, $slug, { rate => '0.025' })`, never by relying on a fallback plan.

Mocks are allowed only for third parties we cannot control (perigrin, 2026-12-10, [ADR 005](docs/decisions/005-priceops-day-one-rulings.md)): Stripe, the Render API and their HTTP. Registry's own code (controllers, the app, Minion, the logger, workflow objects, DAOs) is never mocked: use a real `Test::Mojo` app, a real Minion on the test database, and the real log through its `message` event. A Stripe stand-in prefers `local *Registry::Service::Stripe::..._async`. `t/unit/no-production-redefinitions.t` enforces this.

## Code Style

### Perl Style Guidelines

- **Modern Perl**: Use Perl 5.42.0+ features
- **Object::Pad**: Use for all new classes
- **Signatures**: Included in 5.42 feature bundle (`sub foo ($arg) { ... }`)
- **Try/Catch**: Included in 5.42 feature bundle
- **Experimental Features**: Only `defer` and `declared_refs` still need `use experimental`

### Code Patterns

**DAO Classes:**
```perl
use 5.42.0;

use Object::Pad;

class Registry::DAO::YourClass :isa(Registry::DAO::Object) {
    field $id :param :reader;
    field $name :param :reader;
    
    use constant table => 'your_table';
    
    method your_method ($arg) {
        # Implementation
    }
}
```

**Controller Classes:**
```perl
use 5.42.0;
use Object::Pad;

class Registry::Controller::YourController :isa(Registry::Controller) {
    method your_action {
        # Handle request
        $self->render(template => 'your/template');
    }
}
```

### Template Guidelines

- Use semantic HTML5
- Include ARIA labels for accessibility
- Use HTMX attributes for dynamic behavior
- **Follow the design system** documented in [docs/design-system.md](docs/design-system.md)
- Use design system classes (`.btn`, `.card`, `.container`, `.landing-*`) and CSS custom properties (`var(--color-primary)`, `var(--space-4)`, etc.)
- **Never use Tailwind-style utility classes** (`bg-white`, `text-gray-900`, `rounded-lg`, etc.) -- they do not exist in our CSS

## Submitting Changes

### Pull Request Process

1. **Fork the repository** on GitHub
2. **Create a feature branch** from `main`
3. **Make your changes** following the guidelines above
4. **Add or update tests** for your changes
5. **Ensure all tests pass** (`make test`)
6. **Update documentation** if needed
7. **Commit with clear messages** following conventional commits
8. **Push to your fork** and create a pull request

### Commit Message Format

Follow conventional commits:

```
type(scope): description

- feat: new feature
- fix: bug fix  
- docs: documentation changes
- test: adding or updating tests
- refactor: code restructuring
- perf: performance improvements
```

### Pull Request Guidelines

- **Clear title and description**
- **Reference related issues** (#123)
- **Include test coverage** for new functionality
- **Update documentation** as needed
- **Keep changes focused** - one feature per PR
- **Respond to feedback** promptly

## Getting Help

### Resources

- **Documentation**: Check `docs/` directory
- **Examples**: Look at existing code patterns
- **Tests**: Review test files for usage examples

### Support Channels

- **Issues**: GitHub Issues for bugs and feature requests
- **Discussions**: GitHub Discussions for questions
- **Email**: Technical questions to maintainers

### Development Tips

- **Start small**: Begin with documentation or test improvements
- **Ask questions**: Don't hesitate to ask for clarification
- **Read existing code**: Understand patterns before adding new code
- **Test thoroughly**: Include edge cases in your tests
- **Document changes**: Update relevant documentation

## Code of Conduct

Please be respectful and inclusive in all interactions. We welcome contributions from developers of all skill levels and backgrounds.

## License

By contributing to Registry, you agree that your contributions will be licensed under the same terms as the project (dual-licensed under GPL v1+ and Artistic License 1.0, same as Perl 5).

---

Thank you for contributing to Registry! Your help makes this project better for everyone.
## Short Links to Important Resources

- [Plans](docs/plans) — implementation plans and roadmap documents
- [Decisions](docs/decisions) — architecture decision records (ADRs)
- [Contributing guides](docs/contributing) — coding conventions and development workflow
- [Guides](docs/guides) — how-to guides for common tasks
- [Running in-studio bookings](docs/guides/in-studio-bookings.md) — the guide for a studio's admins and front-desk staff
- [Asking Claude about your programs](docs/guides/claude-connector.md) — for a tenant's admins: connecting claude.ai, what it can read and what it leaves out
- [How tenants gain and run workflows](docs/guides/workflow-entitlements.md) — run rights, why a workflow URL answers 403, and the divergence report
- [Architecture](docs/architecture) — system design and component descriptions
- [Reference](docs/reference) — reference documentation
