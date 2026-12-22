# ABOUTME: Minute of the crochet:assess session on ADR 010 (payment systems), held 2026-12-22.
# ABOUTME: Records the recommendation, the three axes, the full findings ledger, each round, and the residuals carried to refinement.

# Assessment minute: ADR 010, Payment Systems

**Recommendation: accept**

| | |
|---|---|
| Subject | `docs/decisions/010-payment-systems.md` and its design `docs/superpowers/specs/2026-12-22-payment-systems-design.md` |
| Revisions | Round 1 read `3c0e1852`; round 2 `1a8422e1`; round 3 `492206f8`; round 4 `fe5fbf02`. After round 4 the author made one layout-only commit, `f77e36c3`. No participant read it (see "After round 4"). |
| Session date | 2026-12-22 |
| Outcome | Converged in round 4. All six participants who sat in round 4 recommend accept. None holds a blocking finding. None raised one in round 4, the round-4 fresh reader included, and none promoted one. |
| Findings | 107 rows, all findings. 24 blocking (23 raised blocking, 1 promoted: C5), all released by their raisers. 83 residual: 16 answered or closed by their raisers, 67 open and carried to refinement. |

The recommendation is the participants'. The session's drafter wrote this minute. The drafter held no view on the subject, raised no finding and judged none. Every statement of evidence below comes from a participant's report and is attributed to that participant. Classifications are as each raiser declared them. Only a raiser released its own finding. A residual is marked answered or closed only where its raiser said so.

The subject was narrowed between rounds 1 and 2. The first draft held several decisions. The author removed recurring billing above $0, pause, moves between versions, paid overage and layaway, and named them in the design as later decisions, each to get its own ADR. ADR 010 now decides the composition model, the mapping from today's plans, the re-expression and authoring. "Round-1 blocking findings on removed material" below records how those findings were released.

At `f77e36c3`, ADR 010's Status line reads "Proposed". The design's status line still reads "Draft for crochet:assess (round 2: narrowed to the composition model)", which A24, S23, F13, G9 and H6 flag. ADR 009, on which 010 depends, was accepted during the session (`8b24a983`, between rounds 3 and 4). This minute changes neither document.

## Who sat

| role | participant | rounds |
|---|---|---|
| lens | codebase (ids C in round 1; N from round 2, keeping C5) | 1 to 4 |
| lens | Stripe and money (ids S) | 1 to 4 |
| lens | architecture, direction and spec quality (ids A) | 1 to 4 |
| fresh reader | round-2 reader (ids F) | fresh in 2; resumed 3 and 4 (`round-3-fresh2.md`, `round-4-fresh2.md`) |
| fresh reader | round-3 reader (ids G) | fresh in 3 (`round-3-fresh.md`); resumed 4 (`round-4-fresh3.md`) |
| fresh reader | round-4 reader (ids H) | fresh in 4 (`round-4-fresh.md`) |
| author | revised the subject between rounds; wrote a response after each of rounds 1 to 3 | |
| drafter | wrote this minute | |

All participants ran on the fable model; the drafter ran on opus. Each fresh reader read the subject without opening earlier reports, the author's responses or the ledger. Resumed participants were told to read in this order: the subject, then the other reports and every residual row, then the author's response, then the diff. Each was also told to declare its bias toward finding its own bar met. Two report a different reading of the diff. The F reader in round 3: "I did not read the diff separately: I read both files whole at this revision and compared against my round-2 notes". The F and G readers in round 4 read the diff stat only for files other than the subject.

The ids here are this session's own. N is the codebase lens's prefix in this session, where in ADR 009's minute it was the direction lens's.

## The three axes

### 1. Codebase: does the decision agree with the code as it stands?

Answer as the participants left it: aligned.

- Codebase lens, round 4: accept. "No statement about today's code in either document is false at this revision." It checked each claim new to the round-3 edit against the code. For example, "the price's meaning, once or each month, is not a stored term": no column holds it, and `TenantPayment.pm:163-170` names it `monthly_amount`.
- Round-4 fresh reader (H): "Codebase — aligned." It found that the plans are alternatives recorded as `entitlements.payment_plan_id`, that "monthly" is signup's wording, not a stored term, that the sweep refuses a priced meter (`lib/Registry/Job/MeterBillingSetup.pm:207-210`), and that exactly three workflows reach `PublishOfferVersion`.
- How it was reached: four statements in the first draft were found false against the code or ADR 009. The pause sat in a `grants_sql` that 009 does not define, and in a version-level rule (C1). Sign-in was said to run as the platform, though it runs as the tenant (C2). Authoring was said to be one workflow when there are three (C3). Overage was a Stripe graduated tier, which cannot count what an allowance counts (C4). After the narrowing, the mapping did not produce Solo's recurring system (N1, F1) and dropped a share version's price (S15). The model did not say what an entitlement is under several systems (C5, promoted; F2). The Context said nothing can express a price plus a share plus usage, which Solo already is (G1).
- Open on this axis (residual): a published version in a shape the migration refuses has no exit, and no participant checked a real database (N2 and the rows grouped with it). Decision 4's "bought, by paying" does not describe the $0 run-right and operator versions, which are granted directly (A25, S20).

### 2. Architecture: does the decision agree with the decisions in force?

Answer as the participants left it: aligned.

- Architecture lens, round 4: accept. "No conflict with ADRs 003, 005 or 009." ADR 009 is accepted at this revision and "its decision 3 exception is unchanged, so 010's dependency is now on an accepted decision."
- Round-4 fresh reader: "Architecture — aligned. Decision 6 fits ADR 009 Decision 3's named exception (re-express published terms, guarded, no publish, no move). The grants rule is untouched. ADR 003 and 005 §7c are unaffected because no new charge is collected."
- Stripe and money lens, round 4: "ADR 005 §7c is still untouched: no new charge kind, so no new rounding."
- How it was reached: in the first draft the pause lost the history that ADR 009 protects (A3), the scheduled down-move collided with 009's move refusals (A4), and 005 §7c was widened without saying so (A8, S8). All three left with the narrowing. In round 2, a monthly cycle that no holder had accepted was added under 009's exception (F1, A17). It was answered with a mapping rule and with signup's "$0/month" wording.
- Open on this axis (residual): no `Amends:` line for ADR 009's design and the model doc (A21). The "holders saw it" claim holds for platform offers only (S22). Two publishers are not workflow steps and must be ordered against 009's run-right change (N3 and others). ADR 009's minute carried two of its own residuals to this decision: C19 and its N11, on whether "in place" must mean new tables under the immutability triggers. No participant here raised them. The round-3 fresh reader lists "the immutability triggers on published versions against an in-place re-expression" as not examined. Decision 6 still reads "re-expressed in place".

### 3. Direction: is this where the repository is going, and is it stated so that it can be built?

Answer as the participants left it: aligned.

- Architecture lens, round 4: "Right, and honest about its yield. Sequencing the build against the recurring-billing decision is for perigrin and refinement."
- Stripe and money lens, round 4: "The model follows perigrin's ruling, and it now says plainly that it buys stored terms and nothing new for sale."
- Round-4 fresh reader: "It stores what is now convention, narrows what is authorable to what is collectable, keeps 'no branch on an offer's name', and splits the work into decisions an agent can take one at a time. The decision carries no implementation material."
- How it was reached: the first draft was "five or six decisions" (A6) and rested on Stripe mechanics stated wrongly (S1 to S6). The author answered by narrowing. After the narrowing, the publish refusals meant nothing new could be sold. Goal 1 could not pass, and the yield was unstated (A23; also N6, N7, S21, F10). The round-3 edit states it: "Nothing new becomes publishable under this decision."
- Open on this axis (residual): whether to build the model now or with recurring billing has been put to perigrin by the author (author response 3). The codebase lens (N6, round 3) offers this: "a reason to accept the model and let refinement schedule the build with, or just before, the recurring-billing decision." No plan exists yet (see the residuals).

## The ledger

Every finding id from every report. Status is what the raiser last declared. "Open" rows are residuals carried to refinement. The revision column is the revision at which that status was declared. Paths are relative to the repository root. Probes under the session's scratch directory (`codebase/`) are not part of the repository. Line numbers are as the raiser cited them at the revision it read.

| id | raiser | round | blocking or residual | section | consequence if it ships | evidence (short) | status | revision |
|---|---|---|---|---|---|---|---|---|
| C1 | codebase | 1 | blocking | Decision 4 "pause clause lives in `grants_sql`" | Pause put in a construct 009 does not define, in a version-level rule; a pause is per entitlement. | grep `grants_sql` in 009 and code: none; 009 Decision 2 | released r2 by raiser (left the decision; Later decisions 2) | 1a8422e1 |
| C2 | codebase | 1 | blocking | Design §Pausing "sign-in ... run as the platform tenant" | Sign-in mail is the tenant's own use; no platform-invoice payment flow exists. | `Controller/Auth.pm:115-142`; `Notification.pm:399-405`; `OfferVersion.pm:158` | released r2 by raiser (left; Later decisions 2) | 1a8422e1 |
| C3 | codebase | 1 | blocking | Design §Authoring (one workflow; "instalment-plan step") | The two workflows that sell seats keep old steps and stop publishing at the contract. | `workflows/session-setup.yml:35-48`; `in-studio-class-setup.yml:25-28`; `PublishOfferVersion.pm:93-110` | released r2 by raiser (answered: Decision 6 names three workflows) | 1a8422e1 |
| C4 | codebase | 1 | blocking | Decision 3 `per_unit` as a Stripe graduated tier | Stripe would bill a different quantity than the allowance allows. | `OfferVersion.pm:285-311`; `MeteringEvent.pm:149-197`; `MeterBillingSetup.pm:208-211` | released r2 by raiser (left; Later decisions 4) | 1a8422e1 |
| C5 | codebase | 1 | residual; promoted to blocking by C in r2 | Decisions 1, 2, 5; §Payment systems | No rule for what an entitlement is under several systems (once or many; accepted or bought). | `entitlement-schedule-kinds-listed.sql:31-36`; `plan-kinds-classified.t:18` (PASS); `Entitlement.pm:104-124` | promoted by C r2; released r3 by C (Decision 4) | 492206f8 |
| C6 | codebase | 1 | residual | Decision 8 (round 1); §Mapping | A version with no legacy plan row cannot be published or held until three gates are relaxed in the expand PR. | probe `codebase/probe.t`; `migrations-expand-only.t:13-15` | open | 1a8422e1 |
| C7 | codebase | 1 | residual | §Layaway "new state `layaway`" | State check, stamp trigger and `apply_missed_payment` refuse it. | probe; `Entitlement.pm:405-407`; `PriceOps/Hold.pm:13-27` | open (raiser r2: left with its subject, mostly recorded) | 1a8422e1 |
| C8 | codebase | 1 | residual | §Usage, Open question 1 | Allowances are JSON on an immutable row; absent keys must keep their meaning. | probe; `allowance-per-entitlement.sql:27`; `OfferVersion.pm:262-264` | answered r2 (raiser) | 1a8422e1 |
| C9 | codebase | 1 | residual | §Pausing "owed invoices are already tracked" | True for instalments only; no subscription-status handler. | `Entitlement.pm:398-404,612-619`; `Webhooks.pm:184` | open (raiser r2: left with its subject, mostly recorded) | 1a8422e1 |
| C10 | codebase | 1 | residual | §Solo "$0 metered subscriptions exist" | Overstated: subscription exists only for a tenant holder with a priced-meter entitlement; no card. | `MeterBillingSetup.pm:137-161`; `ReportMeterEvents.pm:19-23` | open (raiser r2: left with its subject, mostly recorded) | 1a8422e1 |
| C11 | codebase | 1 | residual | Non-goals (Solo's hard stop); `pack_conditions` | A verified domain already lifts Solo's limit, so it cannot also be the pack condition. | `solo-v5-metering.sql:42-43`; `MeteringEvent.pm:171-172` | open (not recorded in Later decisions, per raiser r2 to r4) | fe5fbf02 |
| C12 | codebase | 1 | residual | §Mapping; Decision 7 (round 1) | Alternatives mapped to "both apply"; re-expression covered Solo only. | `PublishOfferVersion.pm:103-110`; `own-workflow-run-rights.sql:274` | answered r2 (raiser) | 1a8422e1 |
| C13 | codebase | 1 | residual | §Moving "`entitlement-change` ... already governs" | The change policy is seat-shaped; needs new policy fields for memberships. | `OfferVersion.pm:213-225` | open (not recorded in Later decisions, per raiser r2 to r4) | fe5fbf02 |
| C14 | codebase | 1 | residual | Decisions 3, 4, 8 | Plan material in the decision (names, Stripe mechanism). | ADR lines 61-62, 70, 83-85 (round 1) | open (raiser r2: stays residual) | 1a8422e1 |
| C15 | codebase | 1 | residual | Context cites stale "Not yet built" | Nit: metering and instalments are built. | `priceops-model.md` "Not yet built" | answered r2 (raiser) | 1a8422e1 |
| S1 | stripe | 1 | blocking | Decision 4; §Pausing "subscription goes `unpaid`" | Pause signal never arrives for most holders; the setting is the tenant's; canceled is terminal. | docs `/billing/revenue-recovery/smart-retries`, `/billing/subscriptions/webhooks`; `Entitlement.pm:424-431` | released r2 by raiser (left; Later decision 2) | 1a8422e1 |
| S2 | stripe | 1 | blocking | Decision 4 "Paying every owed invoice lifts it" | Registry and Stripe disagree on paid-up; whether paused cycles are owed is a price question. | docs `/billing/subscriptions/overview`; `Entitlement.pm:612-627` | released r2 by raiser (left; Later decision 2 with the ruling named) | 1a8422e1 |
| S3 | stripe | 1 | blocking | Decision 6; §Moving "Up" `create_prorations` | Holder gets the higher version before money is taken, sometimes with no card. | docs `/billing/subscriptions/change-price`, `/manage-fraud`; `MeterBillingSetup.pm:139` | released r2 by raiser (left; Later decision 3) | 1a8422e1 |
| S4 | stripe | 1 | blocking | Decision 2 cycles "week, month or year"; "no new Stripe objects" | Non-monthly fee cannot share a subscription with monthly metered items on the pinned API. | docs `/billing-mode/compare`, `/mixed-interval`; `MeterBillingSetup.pm:239` | released r2 by raiser ($0 and monthly only; Later decision 1) | 1a8422e1 |
| S5 | stripe | 1 | blocking | Decision 3 `per_unit`, "or both", `lifetime` | Lifetime allowance free again each cycle; pack units billed twice. | docs `/pricing-models/tiered-pricing`; `MeterBillingSetup.pm:136-138` | released r2 by raiser (left; Later decision 4) | 1a8422e1 |
| S6 | stripe | 1 | blocking | §Layaway "A missed part pauses the schedule" | `pause_collection` does not hold a schedule's clock; contradicts the next sentence. | docs `/billing/subscriptions/pause-payment`; `Payment.pm:180,206` | released r2 by raiser (left; Later decision 5) | 1a8422e1 |
| S7 | stripe | 1 | residual (needs a ruling) | §Who collects "stamped at sale" | On an open-ended family membership, the share at sale is kept for ever unless updated. | docs `/connect/subscriptions` | open (carried under S17) | fe5fbf02 |
| S8 | stripe | 1 | residual | Constraints "005 §7c"; §Who collects | 005's exception widened; `application_fee_percent` skips off-cycle invoices. | docs `/connect/subscriptions`; `005-...md:95-108` | closed r2 by raiser (fact (b) carried under S17) | 1a8422e1 |
| S9 | stripe | 1 | residual | §Usage packs as invoice item | Collected with the next cycle invoice, after the units are used. | docs `/billing/invoices/subscription` | open (carried under S17) | fe5fbf02 |
| S10 | stripe | 1 | residual | §Usage `per_unit`; Goal 2 | Meter path is platform-account and $0 only. | `Service/Stripe.pm:362-383`; `MeterBillingSetup.pm:207-209` | open (carried under S17) | fe5fbf02 |
| S11 | stripe | 1 | residual | §Moving Down via schedule; per-day price | Schedule overwrite, `end_behavior`, webhook treats schedule invoices as instalments. | docs `/subscription-schedules`; `Webhooks.pm:303-330` | open (raiser r2: residual, carried) | 1a8422e1 |
| S12 | stripe | 1 | residual | §Layaway; Open question 2 | Refund on abandonment debits the tenant; platform keeps its fee. | docs `/connect/charges`; ADR 003 `:87-93` | open (carried under S17) | fe5fbf02 |
| S13 | stripe | 1 | residual | Consequences "$0 metered subscriptions become the base" | No "$0 base" item exists today. | `MeterBillingSetup.pm:136-152` | closed r2 by raiser (sentence gone) | 1a8422e1 |
| A1 | architecture | 1 | blocking | §Mapping with §Payment systems; Decisions 1, 8 | "Price OR share" becomes "price AND share" for every holder. | `PublishOfferVersion.pm:103-111`; `instalment-payment-plans.sql:52` | released r2 by raiser (answered: refused, not converted) | 1a8422e1 |
| A2 | architecture | 1 | blocking | Decision 2 "Both kinds of option have a fixed count and total" | Says a recurring membership has a fixed total. | ADR :54-59 vs design :80-81 (round 1) | released r2 by raiser (answered: instalment option only) | 1a8422e1 |
| A3 | architecture | 1 | blocking | §Pausing; Decision 4 | Cleared flag loses "what could this holder run at T"; entitlement fact in a version rule. | 009 Anti-goals, Decisions 1, 2; `Entitlement.pm:365-381` | released r2 by raiser (left; Later decision 2) | 1a8422e1 |
| A4 | architecture | 1 | blocking | §Moving; Decision 6 | Scheduled down-move meets 009's "not current published version" refusal. | 009 design §5 Refusals; 009 Decision 5 | released r2 by raiser (left; Later decision 3, ruling named) | 1a8422e1 |
| A5 | architecture | 1 | blocking | Consequences vs Decisions 2, 3, 6; "Open for assessment" | Decides what it lists as open. | ADR :94-95; design :259-267 (round 1) | released r2 by raiser (list gone; not fully recorded: A19) | 1a8422e1 |
| A6 | architecture | 1 | blocking (packaging, not direction) | Whole ADR | Several decisions on unverified Stripe mechanics; split, keep the model. | ADR decisions 1-8; 48 files reference `payment_plan` | released r2 by raiser (split) | 1a8422e1 |
| A7 | architecture | 1 | residual | Decisions 3, 4, 7, 8 | Plan material in the decision. | ADR :62, :70, :78-84 (round 1) | answered r2 (raiser) | 1a8422e1 |
| A8 | architecture | 1 | residual | Constraints "005 §7c"; header | Widens 005 without an `Amends:` line. | `005-...md` 7c exception | answered r2 (raiser) | 1a8422e1 |
| A9 | architecture | 1 | residual | Decision 7; §Solo, §Usage | Re-expressed Solo gains an unaccepted missed-payment term; allowance defaults. | `solo-v5-metering.sql:43,91`; `priceops-offer-versions.sql:17-25` | answered r2 (raiser) | 1a8422e1 |
| A10 | architecture | 1 | residual | Decisions 7, 8 | Re-expression covers Solo only; tenants' versions need it too. | `instalment-payment-plans.sql:1-2` | answered r2 (raiser) | 1a8422e1 |
| A11 | architecture | 1 | residual | §Pausing, §Who collects, §Moving | Five failure modes not covered (paused tenant's families, share change, failed move, share on family offer, no card). | design :38-40, :179-197 (round 1); `OfferVersion.pm:156` | open in part (raiser r2: survives as A16, A18, A19) | 1a8422e1 |
| A12 | architecture | 1 | residual | Whole design, security | No section on who may author recurring charges, packs, the unpaid set. | design :156-161, :220-231 (round 1) | open in part (raiser r2: survives as A16, A18, A19) | 1a8422e1 |
| A13 | architecture | 1 | residual | Goals; Anti-goals | Criteria untestable; no test named. | design :59-60, :65-66, :82-83 (round 1) | open in part (raiser r2: survives as A16, A18, A19; restated as A20) | 1a8422e1 |
| A14 | architecture | 1 | residual | Context :43-44 | Cites a stale "Not yet built" list. | `priceops-model.md:432-434` | answered r2 (raiser) | 1a8422e1 |
| N1 | codebase | 2 | blocking | Decision 4 mapping vs Consequences / §Re-expression (Solo) | Mapping gives Solo no recurring system; the rule is "because Solo" or a fourth row. | probe `codebase/probe2.t` (6 Solo, 1 Platform payment processing, 8 one-time); `PlatformTerms.pm:103-104` | released r3 by raiser (fourth mapping rule) | 492206f8 |
| N2 | codebase | 2 | residual (conditional) | Decisions 4/5 "refused, not converted"; "the migration's first check" | One refused published version fails every deploy with no remedy. | `PublishOfferVersion.pm:103-110`; `priceops-offer-versions.sql:19-35`; production not checked | open | fe5fbf02 |
| N3 | codebase | 2 | residual | Decision 6/7 "Every workflow that publishes" | Two non-step publishers write old-shape versions; ordering with 009. | `Workflow.pm:208-217`; `registry-run-right-at-import.sql:65-76` | open | fe5fbf02 |
| N4 | codebase | 2 | residual | Anti-goal "authorable charge Registry cannot collect"; Decision 6 | A share on a family offer is authorable and collects nothing. | `offer-publishing.yml`; `OfferVersion.pm:83-96`; `Tenant.pm:436-441` | open | fe5fbf02 |
| N5 | codebase | 2 | residual | §Mapping | Instalments-only version has no one-time plan to create "that system". | `PublishOfferVersion.pm:103-110` | open | fe5fbf02 |
| N6 | codebase | 2 | residual (for the direction lens to weigh) | Context; Decisions 1, 3, 5 | Re-expresses every version and moves every reader for an always-$0 kind. | `bootstrap-platform-offers.sql:36-44`; 157 test files mention `payment_plan` | answered r4 (raiser: "answered in the text") | fe5fbf02 |
| S14 | stripe | 2 | blocking | Decision 3 "so nothing can be authored that Registry cannot collect" | A priced meter is authorable under 009 and uncollectable. | `offer-version-meters.sql:141`; `MeterBillingSetup.pm:207-210`; `Entitlement.pm:1363` | released r3 by raiser (Decision 3 refuses it) | 492206f8 |
| S15 | stripe | 2 | blocking | Decision 4 mapping; Decision 5 | A share version's price, read today as monthly, is dropped; priced versions become free. | `TenantPayment.pm:163-170`; `PlatformTerms.pm:102-104,120`; `OfferVersion.pm:151-155` | released r3 by raiser (mapped and refused above $0) | 492206f8 |
| S16 | stripe | 2 | residual | Decision 5 with 4; Goal 3 | Refused versions have no exit. | Decision 4/5; `bootstrap-platform-offers.sql:73-77` | open | fe5fbf02 |
| S17 | stripe | 2 | residual | "Later decisions" | Record omits round-1 money facts (S4 extras, S7, S8b, S9, S10, S12). | round-1 rows; design :172-199 (r2), :194-226 (r4) | open | fe5fbf02 |
| S18 | stripe | 2 | residual | Decision 1; §Payment systems | (a) How many systems of one kind; (b) share on an offer whose holder sells nothing. | `Payment.pm:1674-1685` | open | fe5fbf02 |
| S19 | stripe | 2 | residual | Design Intent | Says Solo charges usage fees and that this design delivers Pro. | `solo-v5-metering.sql:91` | open | fe5fbf02 |
| A15 | architecture | 2 | residual | Decisions 4 with 5; design :123-126 | A refused version stops the deploy; no tool removes it; publish can still create the shape. | `PublishOfferVersion.pm:103-111`; `t/dao/priceops-offer-policies.t:48` | open | fe5fbf02 |
| A16 | architecture | 2 | residual (first for refinement) | Decision 1; Goal 1; Buyer options | Which combinations are valid and what a combined entitlement is (C5). | `Entitlement.pm:104-124` | answered r3 (raiser: by Decision 4) | 492206f8 |
| A17 | architecture | 2 | residual | §Re-expression vs mapping | Solo alone gains `recurring` by name; a cycle holders did not accept. | 009 Decision 3; `bootstrap-platform-offers.sql:74-75` | answered r3 (raiser) | 492206f8 |
| A18 | architecture | 2 | residual | Anti-goal :84; Decision 3 | A share on a family offer: publish should refuse it or the anti-goal narrow. | `offer-publishing.yml`; `Entitlement.pm:104-111` | open | fe5fbf02 |
| A19 | architecture | 2 | residual | "Later decisions" | Four round-1 points not recorded (layaway abandonment, up/down test, share on existing family subscriptions, paused tenant's families). | round-1 A5, A11, S7, S12 | open | fe5fbf02 |
| A20 | architecture | 2 | residual | Goals; re-expression guard | No named test; guard true by construction at deploy. | design :82-83, :135-136 (r2), :162-163 (r4) | open | fe5fbf02 |
| A21 | architecture | 2 | residual | ADR header; Constraints | No `Amends:` line for 009's design (`payment_plan_id`) and the model doc. | 009 design §4, §5; `Tenant.pm:1144,1164`; `priceops-model.md:452-455` | open | fe5fbf02 |
| A22 | architecture | 2 | residual (wording) | Design Intent | Intent reads as if Pro and the camp's fee plus membership are delivered; Solo "fees for usage". | design :13-21 | open | fe5fbf02 |
| F1 | fresh (round 2) | 2 | blocking | Decisions 4, 5 vs Consequence 1; mapping vs §Re-expression | No rule produces Solo's recurring system; a monthly cycle no holder accepted. | `bootstrap-platform-offers.sql:37-44,73-74`; 009 Decision 3 | released r3 by raiser (re-checked r4) | fe5fbf02 |
| F2 | fresh (round 2) | 2 | blocking | Decisions 1, 3; anti-goal 4 | A mixed version has no way in; "nothing uncollectable" is false. | `Entitlement.pm:104-110`; `Tenant.pm:1168-1169`; `entitlement-schedule-kinds-listed.sql:31-36` | released r3 by raiser (re-checked r4) | fe5fbf02 |
| F3 | fresh (round 2) | 2 | residual | Decision 4 vs 5 | Refused version has no remedy. | `PublishOfferVersion.pm:103-110`; `priceops-offer-policies.sql:17` | open | fe5fbf02 |
| F4 | fresh (round 2) | 2 | residual | Decision 6; §Authoring | Publishers outside `PublishOfferVersion` must write systems. | `Workflow.pm:214-217`; `registry-run-right-at-import.sql:46-54`; `own-workflow-run-rights.sql:271-279` | open | fe5fbf02 |
| F5 | fresh (round 2) | 2 | residual | Decision 2; Buyer options | Instalments-only versions; several instalment plans; options must be a list. | `session-setup.yml:38-43`; `OfferVersion.pm:524-530` | open | fe5fbf02 |
| F6 | fresh (round 2) | 2 | residual | Goal 2 | `revenue_share` on a family offer becomes a term. | `SessionCart.pm:157` | open | fe5fbf02 |
| F7 | fresh (round 2) | 2 | residual | §Re-expression | Plan-kind readers that define the platform offer must move. | `platform-offer-to-tenants-guard.sql:19-45`; `OfferVersion.pm:143-158` | open | fe5fbf02 |
| A23 | architecture | 3 | blocking | Goal 1 and Intent vs Decision 3 bullet 3; Consequences | Goal 1 cannot pass; yield (nothing new publishable) unstated. | ADR :55-59; design :62-63, :98-101; 23 `lib/` and 157 `t/` files | released r4 by raiser | fe5fbf02 |
| A24 | architecture | 3 | residual (editing slip) | Design §Payment systems / What an entitlement is | `fixed_price` row orphaned; table shows two kinds; "at acceptance" vs "bought"; status line says round 2. | design :93-113 (r3), :96-116 (r4) | open | fe5fbf02 |
| A25 | architecture | 3 | residual | Decision 4 | $0 fixed price is granted directly; a version with no system; mixed case already classified; G2's reason. | `Workflow.pm:208-220` | open | fe5fbf02 |
| A26 | architecture | 3 | residual (wording) | Decision 1 vs Decision 3 | "Usage ... unchanged" beside a new refusal of a priced meter; already-published priced meter unaddressed. | `solo-v5-metering.sql:91` | open | fe5fbf02 |
| N7 | codebase | 3 | residual | Goal 1 vs Decision 3 bullet 3 | Goal cannot pass as a publish-level test. | ADR Decision 3; design Goal 1 | answered r4 (raiser) | fe5fbf02 |
| N8 | codebase | 3 | residual | Decision 4 bullet 1 | Rule already decides the mixed case Decision 3 forbids; leave it to recurring billing. | ADR Decision 4 vs 3 | open | fe5fbf02 |
| N9 | codebase | 3 | residual (wording) | Decision 4 bullet 2 | Drops "per offer"; whether a version needs at least one system. | `entitlement-schedule-kinds-listed.sql:31-36`; `OfferVersion.pm:543-544` | open | fe5fbf02 |
| N10 | codebase | 3 | residual (editing) | Design §Payment systems / What an entitlement is | `fixed_price` row loose from its table. | design, after "### What an entitlement is" | open | fe5fbf02 |
| S20 | stripe | 3 | residual | Decision 4 "bought, by paying then being granted" | $0 fixed price (run rights, operator) is granted without a charge. | `OneTimePayment.pm:135-136`; `Workflow.pm:207-219`; `Entitlement.pm:108-109` | open | fe5fbf02 |
| S21 | stripe | 3 | residual | Goal 1 vs Decision 3; Context | Goal 1 cannot be shown through publish. | ADR Decision 3; design :62-63 | closed r4 by raiser | fe5fbf02 |
| S22 | stripe | 3 | residual | Decision 5 "a term its holders accepted" | Evidence is the platform signup path only; tenants' share versions never shown monthly. | `complete.html.ep:37-38`; `TenantPayment.pm`; `offer-publishing.yml` | open | fe5fbf02 |
| S23 | stripe | 3 | residual (text) | Design table :93-96, :113; status line | `fixed_price` row out of its table; status says round 2. | design :93-96, :112-113 | open | fe5fbf02 |
| G1 | fresh (round 3) | 3 | blocking (false claim; two parts contradict) | Context "Nothing can express a price plus a share plus usage"; Intent; Decision 5 | Accepted on a problem the code does not have; yield unknown. | `bootstrap-platform-offers.sql:42-45,74`; `solo-v5-metering.sql:48-64`; `TenantPayment.pm:169-177` | released r4 by raiser | fe5fbf02 |
| G2 | fresh (round 3) | 3 | residual | Reason for the third refusal vs What an entitlement is | "No path collects a price from an accepting holder" describes a bought version. | design :100-101 vs :107-110 | open | fe5fbf02 |
| G3 | fresh (round 3) | 3 | residual | Design systems table | `fixed_price` row orphaned; "at acceptance" vs "bought". | design :93-96, :113 | open | fe5fbf02 |
| G4 | fresh (round 3) | 3 | residual | Decision 5 vs 6 | A refusal can only abort the deploy; say so in the plan. | `PublishOfferVersion.pm:103-110`; `offer-publishing.yml:29-34` | open | fe5fbf02 |
| G5 | fresh (round 3) | 3 | residual | Decision 5 mapping | Instalments-only must not gain `in_full`. | `PublishOfferVersion.pm:104-111` | open | fe5fbf02 |
| G6 | fresh (round 3) | 3 | residual | Decision 3; anti-goal | A share on a family offer collects nothing. | `OfferVersion.pm:141-158`; `percentage-of-sales-payment.html.ep:23` | open | fe5fbf02 |
| G7 | fresh (round 3) | 3 | residual | Consequences; Decision 7 | Non-workflow plan writers unnamed; `priceops-model.md` not listed for correction. | `Workflow.pm:214`; `registry-run-right-at-import.sql:52`; `priceops-model.md:82-97` | open | fe5fbf02 |
| F8 | fresh (round 2) | 3 | residual (conditional) | Decision 5 vs 6 | Two refused shapes, no exit. | `PublishOfferVersion.pm:103-110,168-175` | open | fe5fbf02 |
| F9 | fresh (round 2) | 3 | residual (editing slip) | Design :93-113 | Table split; "at acceptance"; say "at purchase". | design :93-96, :107-113 | open | fe5fbf02 |
| F10 | fresh (round 2) | 3 | residual (wording) | Goal 1 and Intent vs Decision 3 | "Combines any of" and the camp example refused at publish. | as cited | answered r4 (raiser) | fe5fbf02 |
| F11 | fresh (round 2) | 3 | residual | Decision 4 bullet 2 | Whether a published version needs at least one system. | `priceops-offer-policies.sql:47-53`; `OfferVersion.pm:542-543` | open | fe5fbf02 |
| A27 | architecture | 4 | residual (wording) | Consequences :96-98; Goal 1 :64-66 | (1) Publish becomes narrower than today; (2) usage reads as share-only. | `PublishOfferVersion.pm:103-111`; `Workflow.pm:208-217` | open | fe5fbf02 |
| N11 | codebase | 4 | residual (wording) | Consequences; Goal 1 "a share and usage" | A builder may refuse the fixed-price-with-meter shape run rights write. | `Workflow.pm:208-217`; `allowance-per-entitlement.sql:1-2,33` | open | fe5fbf02 |
| S24 | stripe | 4 | residual (wording) | Consequences "only what it allows today" | Publish allows a subset; the difference is the set S16 says has no exit. | `PublishOfferVersion.pm:103-111`; meters `CHECK >= 0` | open | fe5fbf02 |
| S25 | stripe | 4 | residual (wording) | Context "cannot both apply ... as distinct charges" | Reads as contradicting "Solo already carries a price and a share"; both recorded, only the share collected. | `OfferVersion.pm:151-158`; `TenantPayment.pm:163-170` | open | fe5fbf02 |
| F12 | fresh (round 2) | 4 | residual (editing) | Design :96-116 | Row still loose; "at acceptance"; fix before the plan is written. | design :96-99, :115-116 | open | fe5fbf02 |
| F13 | fresh (round 2) | 4 | residual (editing) | Design :3, :19-20 | Status line says round 2; Intent sentence unwrapped. | as cited | open | fe5fbf02 |
| G8 | fresh (round 3) | 4 | residual (wording) | Consequences :96-98; Goal 1 :64-66 | "A fixed price alone" read as "no meters" would fail workflow creation. | `Workflow.pm:208-217`; `own-workflow-run-rights.sql:274-276` | open | fe5fbf02 |
| G9 | fresh (round 3) | 4 | residual (editing) | Design :96-99, :116; status line :3 | Row orphaned; fix in the commit that records acceptance. | design :3, :96-99, :112-116 | open | fe5fbf02 |
| G10 | fresh (round 3) | 4 | residual (wording) | Consequences "only what it allows today" | Publish also allows less than today. | `PublishOfferVersion.pm:103-110` | open | fe5fbf02 |
| H1 | fresh (round 4) | 4 | residual | Design Payment systems / What an entitlement is | `fixed_price` row stranded 15 lines lower; renders as pipes. | design :96-99, :115-116 | open | fe5fbf02 |
| H2 | fresh (round 4) | 4 | residual | Consequences "only what it allows today" | Publish narrows; `docs/guides/publishing-offers.md:135` not listed for correction. | `PublishOfferVersion.pm:103-111`; `OfferPrice.pm:50-53` | open | fe5fbf02 |
| H3 | fresh (round 4) | 4 | residual | Decision 6 vs 5 | "Refused" must mean the migration aborts; operator's next step unstated. | `bootstrap-platform-offers.sql:73-81`; `OfferVersion.pm:146-155` | open | fe5fbf02 |
| H4 | fresh (round 4) | 4 | residual | Decision 4, for combinations Decision 3 refuses | A fee plus membership would be seats; the later ADR must restate or amend. | `Entitlement.pm:104-123`; `instalment-payment-plans.sql:86` | open | fe5fbf02 |
| H5 | fresh (round 4) | 4 | residual | Consequences / Goal 1 "a fixed price alone" | Read literally it would refuse `grant_own_run_right`. | `Workflow.pm:208-217` | open | fe5fbf02 |
| H6 | fresh (round 4) | 4 | residual | Design header; Consequences | Status says round 2; `priceops-model.md` and `publishing-offers.md` not named for correction; at least one system unstated. | `priceops-model.md:34-35,82,149,410-420`; `OfferVersion.pm:541-543` | open | fe5fbf02 |

Notes on ids. The codebase lens used C in round 1 and N for findings new from round 2. It kept C5, which it promoted in round 2. The round-2 fresh reader kept F when resumed, and the round-3 fresh reader kept G. Rows that describe the same matter are each kept as their raiser wrote them. They are grouped under "Residuals carried to refinement".

## Per-round record

Revisions and growth guard. An edit between rounds should answer a held blocking finding, and a residual should never add to the subject.

| round | revision read | revision after the round | diff of the subject (ADR; design) | blocking held at the end of the round | what the author's response claims to answer | guard |
|---|---|---|---|---|---|---|
| 1 | `3c0e1852` | `1a8422e1` | +51 / -62; +119 / -187 | A1-A6, C1-C4, S1-S6 | A6 (narrowed to the model); S1, S2, A3, C1, C2 (pause out); S3, A4 (moves out); S4; S5, C4 (overage out); S6, A5 (layaway and the open list out); A1; A2; C3. The response also lists residuals A9, A10 and C12 as "touched by removal". | holds for the blocking answers: the subject shrank. One change is attributed to residuals: the re-expression widened from Solo to every published version in every schema (A10, C12). Its raisers recorded A9, A10 and C12 as answered in round 2, and no participant objected to the change. |
| 2 | `1a8422e1` | `492206f8` | +21 / -7; +28 / -4 | C5, N1, F1, F2, S14, S15 | S14 (refuse a priced meter); S15, N1, F1 (fourth mapping rule; a share version above $0 refused); C5, F2 (new Decision 4; refuse a fixed price with any other system). Decisions renumbered. | holds: each change answers a held blocking finding. The F2 answer left Goal 1 unable to pass (A23, N7, S21, F10). |
| 3 | `492206f8` | `fe5fbf02` | +12 / -3; +6 / -3 | A23, G1 | G1 (Context states the real gap; Intent); A23 (Goal 1 separates the model from publish; "Nothing new becomes publishable"). Build order put to perigrin separately. | holds |
| 4 | `fe5fbf02` | none read (see "After round 4") | n/a | none | n/a | n/a |

The range `3c0e1852..1a8422e1` also holds ADR 009's own round revisions (`d946c8b7`, `5c4eae13`, `075118c0`), which changed 009 and its design. The range `492206f8..fe5fbf02` also holds `8b24a983`, which accepted ADR 009 and added its minute, an ADR 004 line and a `CONTRIBUTING.md` line. None of these files is this session's subject.

### After round 4

`f77e36c3` ("move the orphaned fixed_price row back into its table (layout only; residuals A/G9/H1)") changes only the design, by +1 / -1. `git show f77e36c3` shows that it removes the line `` | `fixed_price` | `price_cents`, `currency` | at acceptance, or through its chosen option, as one-time and instalment plans are now | `` from after "This replaces deciding by the one chosen plan's kind." It adds the identical line as the third row of the payment-systems table, after `recurring`. No text changes. No participant read this revision. A24, N10, S23, G3, F9, F12, G9 and H1 stay as their raisers declared them. The raisers also asked for the row's "at acceptance" to read "at purchase" (F9, A24, G9) and for the design's status line to be updated (A24, S23, F13, G9, H6). This commit makes neither change.

### Round-1 blocking findings on removed material

The round-2 brief let a raiser release a finding whose subject left the decision on three conditions. The decision no longer says it. Nothing left in the decision depends on it. The design records it for the later decision. Each raiser released its own, in round 2:

| id | matter | where the raiser found it recorded | raiser's note |
|---|---|---|---|
| A3 | pause loses history | Later decision 2 ("a fact about one entitlement, and it needs a history") | nothing depends: one grants rule unchanged; Solo's recurring carries no missed-payment term |
| A4 | down-move vs 009's refusals | Later decision 3, with "does acceptance pin the version?" open | |
| A5 | decides what it lists as open | the open list is gone | "Not fully recorded for later: see A19" |
| A6 | several decisions in one | later decisions named in the ADR and design | the `layaway` state left with layaway and is recorded |
| C1 | pause in `grants_sql` | Later decisions 2 | design: "There is one grants rule, and this design does not change it" |
| C2 | sign-in runs as the tenant | Later decisions 2, citing `Auth.pm:115-142` | the ruling's sentence stays quoted, now flagged |
| C4 | `per_unit` as a graduated tier | Later decisions 4 | |
| S1 | retries exhausted is not `unpaid` | Later decision 2, first bullet | |
| S2 | which invoice lifts a pause; are paused cycles owed | Later decision 2, ruling named | |
| S3 | move up before payment | Later decision 3; missing card under 1 | |
| S4 | cycle intervals vs monthly meters | Later decision 1 | Decision 3 allows only $0, the design only monthly |
| S5 | graduated tier vs lifetime allowance and packs | Later decision 4 | its priced-meter remainder became S14 |
| S6 | pausing a schedule | Later decision 5 | |

A1, A2 and C3 were answered in the text, not removed. Four raisers said that round-1 material had left the subject without being recorded for the decision that will need it: A19, S17, C11 and C13. These are carried below.

### Counts by round

| round | blocking raised | residual raised | released or closed in the round | blocking held at the end | outcome |
|---|---|---|---|---|---|
| 1 | 16 (A1-A6, C1-C4, S1-S6) | 26 | 0 | 16 | another round owed |
| 2 | 5 (N1, F1, F2, S14, S15); C5 promoted | 22 | 26 (the 16 round-1 blocking; A7, A8, A9, A10, A14, C8, C12, C15, S8, S13) | 6 | another round owed |
| 3 | 2 (A23, G1) | 21 | 8 (C5, N1, F1, F2, S14, S15; A16, A17) | 2 | another round owed |
| 4 | 0 | 15 | 6 (A23, G1; N6, N7, S21, F10) | 0 | converged |

Totals: 107 findings. 24 blocking, all released. 40 released or closed in all. 67 residual open.

### Recommendations by participant and round

M = modify, A = accept; a dash means the participant did not sit.

| participant | 1 | 2 | 3 | 4 |
|---|---|---|---|---|
| codebase | M | M | A | A |
| Stripe and money | M | M | A | A |
| architecture | M | A | M | A |
| round-2 fresh reader (F) | - | M | A | A |
| round-3 fresh reader (G) | - | - | M | A |
| round-4 fresh reader (H) | - | - | - | A |

Round 4, confirmed from each report: codebase "accept ... I hold nothing"; Stripe and money "accept. I hold nothing blocking"; architecture "accept. I hold nothing blocking. A23 is released"; F "accept. I hold nothing blocking"; G "accept. I hold nothing blocking"; H "accept. I looked for a blocker and did not find one". No round-4 report promotes a residual.

### What each round turned on

As the reports state it:

- **Round 1** (`3c0e1852`). All three lenses recommended modify. The Stripe lens found five mechanisms "stated in a way Stripe does not behave": the pause signal (S1, S2), up-moves before payment (S3), cycle intervals (S4), graduated tiers (S5) and pausing a schedule (S6). The codebase lens found four statements false against the code or 009 (C1 to C4). The architecture lens found the mapping turning alternatives into both (A1), a false sentence (A2), pause and moves against 009 (A3, A4), open questions decided (A5), and "not one decision" (A6).
- **Round 2** (`1a8422e1`). The author narrowed the subject to the composition model. All sixteen round-1 blocking findings were released. The codebase lens promoted C5 (what an entitlement is under several systems), saying: "With five removed it is the decision's own subject." New blocking findings were the mapping not producing Solo's recurring system (N1, F1), a mixed version with no way in (F2), a priced meter authorable and uncollectable (S14), and a share version's price dropped (S15). The architecture lens alone recommended accept.
- **Round 3** (`492206f8`). All six were released. The F2 fix made Goal 1 unpassable and left the yield unstated (A23). The round-3 fresh reader found the Context false, since Solo already carries a price, a share and usage (G1). Codebase, Stripe and F recommended accept.
- **Round 4** (`fe5fbf02`). A23 and G1 were released. Six participants, six accepts, no blocking finding. Five reports carried the orphaned table row. The author moved it after the round (`f77e36c3`).

### What participants declared they did not examine

Consolidated:

- Stripe behaviour beyond the pages the Stripe lens cited in round 1. After round 1 the decision makes no Stripe claim; F (round 2), G (round 3) and H (round 4) each checked two "Later decisions" statements against the docs and found them true.
- Whether Billing Meters work under a `Stripe-Account` header (S, round 1).
- Taxes, disputes, SCA and currencies (S, round 1).
- Any real or deployed database. So no participant checked whether a share-or-price version, a share version priced above $0 or a priced meter exists outside the seeds (N2, A15, S16 and others).
- The payment-plan readers one by one. The codebase lens tabled them in round 1 and judged expand-then-contract feasible for each; the others did not trace them.
- In-flight workflow runs holding old-shape plan data, and the immutability triggers against an in-place re-expression (G, round 3).
- The metering of tenant sign-in mail beyond `Auth.pm:115-142` (F, G).
- `Payment.pm` beyond fee stamping and schedules; the after-school `pricing_plans` path; templates; the storefront (C, round 1).
- ADR 009's plan and its own soundness, which every participant took as given.

Tests run: `t/database/plan-kinds-classified.t` (codebase lens, round 1: PASS, 11 tests). Scratch probes run: `codebase/probe.t` (round 1) and `codebase/probe2.t` (round 2). No participant ran the full suite.

## Residuals carried to refinement

All 67 open residual rows, grouped by subject. Each id appears once. The drafter ranks nothing. Where participants said what comes first, that is recorded as theirs.

### What participants put first

**1. A refused published version has no exit, and production data is unchecked.**

N2, A15, S16, F3, F8, G4, H3. Also the wording "publish still allows only what it allows today", which hides the narrowing: A27, S24, G10, H2.

The migration refuses two shapes: a share-or-price version and a share version priced above $0. Both can be published today. A published version cannot be edited or deleted. The participants say:

- Architecture (round 4) "looked hardest at" this.
- Stripe (round 4): "the gap is the refused versions' exit (S16)".
- Codebase (round 4): "Now that ADR 009 is accepted, its `offer-publishing` tooling for platform versions is the likeliest way a priced share version appears."
- What every round-4 lens asks for: the plan has publish refuse both shapes in a PR that ships before the migration, and says what an operator does if the first check still finds one.

N2's raiser in rounds 2 to 4: "Production or any real tenant data (N2)" not checked. No participant checked it.

**2. The plan must be written, with a guard that means something.**

A20, A13.

A (round 1) said that 010 "has no plan". `docs/superpowers/plans/` holds none for ADR 010 at `f77e36c3`. Every round-4 lens sends its residuals "to the plan".

- The Stripe lens (round 4) "looked at hardest" A20: "the guard is the only thing standing between the migration and a holder's money ... The plan should compare terms derived from old rows with terms derived from new ones."
- The codebase lens's round-1 reader table found expand-then-contract feasible for every reader, with "157 files under `t/`" mentioning `payment_plan`.
- On sequencing, the author put to perigrin whether to build the model now or with recurring billing (author response 3). Architecture, codebase, Stripe and G (round 4) each say it is perigrin's to rule.

**3. The design's payment-systems table.**

A24, N10, S23, G3, F9, F12, G9, H1. What participants said about when to fix it:

- Architecture (round 4): "it should be fixed before the file is merged".
- G9: "in the commit that records acceptance, since agents build from this file".
- F12: "Fix before the plan is written".

`f77e36c3` moved the row back into the table and changed no text. "At acceptance" (against "bought") and the design's "round 2" status line remain.

### A. Decision 4 and the readers that classify an entitlement

C5 and A16 are closed. The codebase lens (round 3): "With Decision 4 the stamp and the exclusion predicate have a rule to derive from."

- A $0 fixed price is granted directly, not bought (run rights, `operator`): A25, S20
- The rule already classifies the fee-plus-membership case that Decision 3 forbids; leave it to the recurring-billing ADR: N8, H4
- "Per offer" missing from the ADR; whether a published version needs at least one system: N9, F11
- The stated reason for the third refusal describes a bought version: G2
- Gates to relax in the expand PR (no legacy plan row): C6
- Plan-kind readers that define the platform offer (`offer_versions_keep_platform_offer`, `platform_offer_rows`): F7

### B. Mapping edge cases

- Instalments-only versions; several instalment plans; must not gain `in_full`: N5, F5, G5
- "Usage ... unchanged" beside the priced-meter refusal; an already-published priced meter: A26

### C. Publishers outside the publish step, and ordering with ADR 009

- `Workflow.pm` run-right grant and the `registry-run-right-at-import` trigger write old-shape versions: N3, F4, G7. G7 also names `priceops-model.md` for correction.

### D. A revenue share on an offer whose holder sells nothing

- Authorable, collects nothing; publish refuses it, or the anti-goal narrows: A18, N4, F6, G6, S18. S18 also asks (a) how many systems of one kind a version may carry.

### E. The monthly fee as an accepted term

- "Holders saw it" holds for platform signup only; later decisions must not treat a tenant's share version's cycle as accepted: S22. F (round 4) agrees with scoping the sentence to platform offers.
- "A price and a share cannot both apply as distinct charges": both recorded, only the share collected: S25

### F. Wording in the ADR and design

- "A fixed price alone" read as "no meters" would refuse the run-right shape: N11, H5, G8
- The Intent says Solo charges usage fees and reads as delivering Pro: A22, S19
- Design status line and the unwrapped Intent sentence: F13

### G. What the later decisions start from

- Round-1 points not recorded under "Later decisions": A19 (layaway abandonment, the up/down test, a tenant's new share on existing family subscriptions, a paused tenant's families), S17 (off-cycle fee, pack invoice item, platform-only meters, layaway refunds, the share on an open-ended membership), C11 (a verified domain already lifts Solo's limit), C13 (`entitlement-change` is seat-shaped)
- Round-1 residuals whose subject left the decision, carried as their raisers left them: S7, S9, S10, S11, S12 (Stripe), C7, C9, C10 (codebase, "mostly recorded"), A11, A12 (architecture, "survive in part as A16, A18, A19")

### H. Amends and documents

- No `Amends:` line for ADR 009's design and the model doc: A21
- `priceops-model.md` and `docs/guides/publishing-offers.md` not named for correction: H6

### I. Mechanics in the decision

- C14. Its raiser kept it residual in round 2. The round-4 fresh reader found "no implementation material" in the decision.

### Carried from ADR 009's minute

These are not rows in this ledger. ADR 009's minute placed C19 and N11 for ADR 010's assessment: "In place" must mean new tables, and a refused conversion stops the deploy. No participant in this session raised or examined them. Decision 6 still reads "re-expressed in place".

## Record

The session's scratch directory holds the participants' reports for each round, the briefs, the author's three responses and the probes. They are not part of the repository. This minute carries the ledger in full and the record of each round. Participants are quoted only where a statement is attributed to them.
