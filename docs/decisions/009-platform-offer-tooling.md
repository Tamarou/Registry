# ABOUTME: Architecture Decision Record for giving the platform's own offer a tool path: bundles, publish, accept.
# ABOUTME: Records perigrin's rulings of 2026-12-22 from the PriceOps re-audit (#579): existing tenants keep what they agreed to.

# ADR 009: Platform Offer Tooling

**Status:** Proposed

**Date:** 2026-12-22

**Asked:** the PriceOps re-audit, GitHub issue #579 (pillar 5 violated for the
platform's own offer).

**perigrin's rulings** (2026-12-22, his words where quoted):
- "Existing tenants stay with what they agreed to."
- Workflow-list changes move everyone automatically at deploy; pricing changes
  apply to new signups only, and an existing tenant moves only by accepting
  ("This is a good rule of thumb").
- Solo's run rights come from a bundle of shipped workflows (approach A, chosen
  over automatic copy-forward).
- The tooling (bundle, publish, accept) "should just be workflows".

Everything else here is the author's design built on those rulings.

Design: `docs/superpowers/specs/2026-12-22-platform-offer-tooling-design.md`.
Plan: `docs/superpowers/plans/2026-12-22-platform-offer-tooling.md`.

---

## Context

- **No tool can change Solo.**
  - Solo v1–v6 and every move of holders between them were hand-written sqitch
    migrations. Each duplicates `OfferVersion->draft`/`publish` in SQL, skips
    `publish`'s checks, and moves holders without `accept_platform_offer`'s
    workflow copying.
  - `offer-publishing` refuses any offer with allowances or meters
    (`PublishOfferVersion.pm:113-119`).
  - No DAO moves a tenant between platform versions.
- **Most bumps weren't pricing changes.** Four of the five bumps followed a
  shipped or retired workflow, because each version lists run rights one by one
  (perigrin's 2026-11-26 ruling built the grant into the offer).
- **v5 imposed new terms.** It moved holders onto a new limit under terms they
  never accepted. That was ruling-allowed only while no real tenants exist.

## Decisions

1. **Shipped workflows are a bundle.**
   - A version may grant a bundle resource. Its members are recorded in an
     append-only membership table with in-effect ranges, so "what could this
     holder run at T" stays answerable.
   - **Membership:** `workflow import` keeps the `bundle:shipped workflows`
     membership current, and a delete trigger closes a deleted workflow's
     membership. Shipping or retiring a workflow publishes no version and moves
     no holder.
   - **Other bundles** are made in the operator-only `resource-bundles` workflow.
2. **One rule for what a version grants.** `OfferVersion->grants_sql` is
   resource, set, or a bundle member in effect at T. It replaces every
   hand-written join in the DAO and in database functions.
3. **Solo v7 is the last migration that moves holders.**
   - It is v6 plus the bundle, keeping v6's explicit list so the release still
     serving during a deploy loses no run right.
   - Its guard compares every column.
   - Afterwards `t/database/no-pricing-in-migrations.t` refuses any migration
     that writes offers, versions, entitlements or membership.
4. **Operators publish platform versions through `offer-publishing`.**
   - Copying forward carries every term.
   - Publishing a platform offer needs the `operator` right.
   - The new version is for new signups, and existing holders keep theirs.
5. **Tenants move to newer terms only by accepting them.**
   - They do it in `platform-terms-change`, through
     `Tenant->move_platform_terms`: one transaction, one instant, the same
     workflow copying as signup.
   - No operator action moves a tenant onto pricing it hasn't accepted.
6. **Terms at a past time resolve after a move.** The past-time lookup counts
   ended-by-move entitlements and still excludes refunded ones.

## Consequences

- Shipping code no longer edits the pricing model.
- Pillar 5 holds for the platform offer, and the five copy-forward migrations
  become history.
- Several pricing versions will be held at once. That is intended.
- `grants_sql` becomes the place where ADR 010's pause clause goes.
- Docs `publishing-offers.md` §5 and `priceops-model.md` are corrected to match.
