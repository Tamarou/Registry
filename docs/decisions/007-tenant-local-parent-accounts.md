# ABOUTME: Architecture Decision Record keeping per-studio (tenant-local) accounts beside registry memberships.
# ABOUTME: Records the two identity models, which one decides a role, and when to revisit.

# ADR 007: Per-Studio Parent Accounts

**Status:** Accepted

**Date:** 2026-12-09

**Asked:** the `priceops-day-one` backlog (issue 01a20921-8b46). perigrin's
ruling: "keep per-studio (tenant-local) parent accounts; write the rule in an
ADR; code stays."

---

## Context

Registry has two kinds of account:

- **Registry users** live in `registry.users`. They act in a studio through a
  `registry.tenant_users` membership, whose `role` decides their authority
  there. Operators, studio owners and invited staff are registry users.
- **Tenant-local users** exist only in one studio's own `users` table. They are
  parents who signed up at that studio's storefront, and staff the studio made
  for itself. They cannot hold a membership, because
  `registry.tenant_users.user_id` is a foreign key to `registry.users`.

So two models decide authority. `Registry::DAO::Tenant->role_in`
(`lib/Registry/DAO/Tenant.pm`) reads a membership first. If there is none, and
the id is not a registry user, it falls back to that studio's own
`users.user_type`.

## Decision

Keep both. A parent's account belongs to the studio they booked with. The same
person booking with two studios has two accounts, two passwords and two
histories, and neither studio can see the other's.

The rule `role_in` encodes is the intended model:

1. A registry membership, when one exists, is the only answer.
2. A registry user with no membership in a studio has no role there. They never
   fall back to that studio's local row.
3. A tenant-local account's role is its studio's own `user_type`. It counts in
   that studio only.

## Consequences

- No migration unifies accounts, and `role_in`'s fallback stays.
- A family using two studios signs up twice. That is the accepted cost of each
  studio owning its families' data.
- Anything that grants authority must go through `role_in`, never read
  `user_type` directly. Otherwise a registry user's stale local row could grant
  a role their membership does not.
- Cross-studio features for parents, such as one login or one payment method
  across studios, need this ADR revisited first.

## Revisit when

- Parents ask for one account across studios.
- A feature needs to know that two tenant-local accounts are the same person.
