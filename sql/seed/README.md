# Seed scripts

One-off SQL scripts that pre-populate a tenant with real-world data.
These are not sqitch migrations -- they run by hand against a specific
environment, typically once, when standing up a new customer.

## `sacp-tenant.sql`

Adds Super Awesome Cool Pottery's program data to the `sacp` tenant.
It does not create the tenant: SACP signs up like any studio, by walking
`/tenant-signup` with subdomain `sacp` and accepting Solo, which
provisions the tenant and its platform entitlement together. Run against
a database without `sacp`, the script exits non-zero and writes nothing.

It seeds:

- Program types: afterschool, summer-camp, workshop, wheel-class,
  pyop, field-trip, birthday-party
- Locations: the SACP studio (930 Hoffner Ave, Orlando) and
  Dr Phillips Elementary

It seeds no projects. Victoria creates programs in `session-setup`, as
PriceOps offers; the old seeded drafts (Summer Camp 2026, After-School at
Dr Phillips) were old-model programs and are gone.

The script is idempotent -- running it repeatedly leaves the same rows. It
also strips the unused `enrollment_rules` and `default_price` keys from
program type configs the program-types migration created earlier.

Order: it is run by hand, never by a migration or the Makefile, and only
after signup has created `sacp`.

### Usage

First sign up `sacp` through `/tenant-signup` (dev or production),
accepting Solo. Then:

Local dev:

    psql registry -f sql/seed/sacp-tenant.sql

Production (Render):

    psql "$PROD_DB_URL" -f sql/seed/sacp-tenant.sql

Safe to re-run on either. Run from a trusted shell (Render shell /
deploy job / your admin laptop), not a developer's CI environment.

### A dev database that already has `sacp`

The `workflow-run-entitlements` migration refuses to deploy while any
studio tenant holds workflow copies, and names each one. No platform offer
grants a studio run rights yet; a later Solo version will list them (ADR 004,
ruling (a)). A dev database where `sacp` was signed up before that migration
stops there. To get past it:

1. Run `make reset`, which drops, re-creates and deploys the dev database.
2. Sign `sacp` up again through `/tenant-signup`.
3. Re-run this script.

Production has no studio tenants, so it deploys cleanly.

### Data currency

This script captures SACP's offerings as of 2026-04-20, scraped from
superawesomecool.com. It's a one-time bootstrap, not a source of
truth -- once Victoria starts authoring programs through the admin
dashboard, the dashboard wins. Don't treat this file as canonical
data or try to keep it in sync with the site.
