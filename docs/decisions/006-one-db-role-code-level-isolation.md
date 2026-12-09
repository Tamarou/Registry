# ABOUTME: Architecture Decision Record accepting one database role for every tenant, with isolation enforced in code.
# ABOUTME: Records the risk, the tests that guard it, and when to revisit it.

# ADR 006: One Database Role, Isolation in Code

**Status:** Accepted

**Date:** 2026-12-09

**Asked:** the `priceops-day-one` backlog (issue 01a20cd0-441a). perigrin's
ruling: "accept one DB role with code-level isolation as a recorded risk (ADR),
connector isolation tests as the guard; revisit before multi-region or
third-party DB access."

---

## Context

Every tenant has its own Postgres schema, cloned from `registry`. Every
connection uses the same database role and differs only in `search_path`
(`Registry::DAO` sets `[ $schema, 'public' ]`). `sql/deploy/users.sql` grants
`SELECT` on `registry` to `public`, and nothing uses row-level security.

So the database does not stop a tenant's connection reading or writing another
tenant's schema, or writing `registry.*`, if the code tells it to. That matters
most for `registry`: the platform's resources, offers, entitlements and
allowances live there, and "only registry rows count" (who holds the run
rights, who may send mail) is a convention of the queries, which qualify
`registry.` explicitly and never read a tenant's own copy of those tables.

## Decision

Keep one database role. Isolation between tenants, and between a tenant and
`registry`, is enforced in code, and this is a **recorded risk**, not a
property the database guarantees.

What the code does, and the guard for each:

- **SQL lives only under `lib/Registry/DAO/`** (and `lib/Registry/DAO.pm`), so
  there is one place to review for a missing schema. `t/unit/no-sql-outside-dao.t`
  enforces it, and its allowlist may only shrink.
- **A request reaches a tenant only through the host it names.** No connector
  tool takes a tenant argument; a token from one tenant is refused at another.
  `t/security/connector-isolation.t` is the guard for the connector, and
  `t/security/cross-tenant-isolation.t` for the web application.
- **Platform rights are read from `registry` by qualified name** (`Tenant->holds`,
  `MeteringEvent->entitlement_for`, `OfferVersion->platform_terms_row_for_tenant`).
  An entitlement a tenant writes in its own cloned tables grants nothing
  (`t/dao/a-new-tenant-cannot-spend-our-reputation.t`,
  `t/security/operator-right-entitlement.t`). The name those queries match is
  unique among registry's resources (migration `registry-resource-names-unique`,
  pinned in `t/dao/registry-resource-identity.t`), and any registry offer
  buying `email sending` grants it.

## Consequences

- A bug in a query, a missing `registry.` qualifier or a wrong `search_path`
  can cross tenants or let a tenant write `registry.*`, and the database will
  not refuse it. The isolation tests above are what notice.
- A new place that runs SQL, or a new connector tool, must come with a
  cross-tenant test like those.
- Separate roles or row-level security would make the database refuse it, at
  the cost of a role per tenant (or a policy on every table) to provision,
  migrate and pool.

## Revisit

Before either of these, give each tenant its own role (or RLS) and make
`registry` writable only by the platform's role:

- **multi-region**, where a database or replica sits outside the one trusted
  deployment, or
- **third-party database access**, where anyone but the application holds a
  connection (a reporting tool, a partner, a support console).
