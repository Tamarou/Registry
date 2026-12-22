# ABOUTME: Architecture Decision Record for giving the platform's own offer a tool path: bundles, publish, accept.
# ABOUTME: Records perigrin's rulings of 2026-12-22 from the PriceOps re-audit (#579): existing tenants keep what they agreed to.

# ADR 009: Platform Offer Tooling

**Status:** Accepted 2026-12-22, at revision `075118c0`, through crochet:assess (converged in round 5). Minute: `docs/assessments/009-platform-offer-tooling.md`.

**Date:** 2026-12-22

**Amends:** ADR 004 (a), whose consequence "a workflow added later is granted
only when an offer version lists it" this replaces for the shipped workflows.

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
- **ADR 004 (a) rejected a data-driven set because it "breaks immutability".**
  The membership history below answers that. A version still names exactly
  what it grants (the bundle), and what the bundle held at any time stays
  recorded, so "what could this holder run at T" keeps one answer.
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
     membership. Only positive evidence closes one: a complete, error-free
     import, or the workflow's deletion. Members are the shipped workflow
     files, not every registry-authored row. Shipping or retiring a workflow
     publishes no version of an offer tenants hold and moves no holder.
   - **Registry's own per-workflow run rights** are published through the DAO
     wherever a registry workflow is created (import and Workflow Builder), as
     tenants' are, not by the SQL trigger that does it today.
   - **Other bundles** are made in the operator-only `resource-bundles` workflow.
     Their members are run rights only. Once a published version names one, its
     membership is fixed, so only the shipped bundle changes after publication.
2. **One rule for what a version grants.** A version grants a resource at T if
   it names it, or names a bundle that held it at T. That rule has one
   definition, in the database, used by every DAO reader and every database
   function that asks, in every schema.
3. **Solo v7 is the last migration that moves holders.**
   - It is v6 plus the bundle, keeping v6's explicit list so the release still
     serving during a deploy loses no run right.
   - Its guard compares every column.
   - Afterwards no migration publishes a version or moves a holder, and a test
     enforces it. A migration may still re-express already-published terms in a
     new shape, with a guard proving them identical, as a named exception.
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
- The grants rule is the one place any later condition on a grant goes.
- Docs `publishing-offers.md` §5 and `priceops-model.md` are corrected to match.
