# ABOUTME: Minute of the crochet:assess session on the plan by which the Claude connector reads and runs workflows (#576).
# ABOUTME: Records who sat, the blocking findings and how each was settled, and the residuals carried to the issues.

# Assessment minute: the connector reads and runs workflows

**Recommendation: accept.** Two rounds, both on 2026-12-28. In round 2 the assessor accepted and neither raised nor held a blocking finding.

Subject: `docs/superpowers/plans/2026-12-28-connector-runs-workflows.md`, 23 tasks in six pull requests. Its design, `docs/superpowers/specs/2026-12-23-connector-runs-workflows-design.md`, was approved by perigrin on 2026-12-28.

Participants: one independent assessor (A), in both rounds. The drafter, the session that wrote the plan, answered the findings and held no vote. So this rests on one view and not on several, as the assessments of the pages did.

It covers all four milestones: `connector-runner`, `connector-reads`, `connector-works` and `tenants-for-others`.

## Ledger

| id | round | class | consequence if it ships | answer | status |
|---|---|---|---|---|---|
| B1 | 1 | blocking | answers that a page does not show are lost for the connector: `LocationDetails` takes a part of an address that is not sent for a blank one, and the shipped page shows neither `unit` nor `country`. A browser is saved from this by code in the controller, which the connector would not pass through | what adds the unshown answers moves into the runner with the note of the page (`note_sent`, `add_unshown`, task 4); `submit` and `revise` call it for every caller (task 5); the connector sends the page's note back (task 15); a location with a unit and a country is renamed in conversation and keeps both (task 17) | released, round 2 |
| B2 | 1 | blocking | who gets into a new tenant, and in which role, is not certain: signup takes whoever has the username, typed or made from a team member's address, and `provision` copies the role that an account has elsewhere. A stranger may join, or the tenant may have no admin | an account is attached by its email address alone, a typed username that is taken is refused, and `provision` takes the role chosen for each person. The branch `claude/email-in-any-case` does this, and pull request F waits for it. The older `users` list, which nobody checked, goes (task 3). A test names everybody who is in a new tenant, with their role (task 21) | released, round 2 |

## Residuals, carried to the issues

Raised in round 2. All are in the plan and in the issue named.

| id | For | What |
|---|---|---|
| R1 | Task 12, "Take an offer off sale, put it back and remove it" | **The most important.** A run that began while an offer was on sale could put it back on sale, because `newest_published` is still the version it began from. The run records whether the offer was on sale when it was chosen, and under the offer's lock publishing is refused when that has changed, or when the offer was removed in the meantime. A test for each. |
| R2 | Task 12, the same issue | The end of a hold needs a time zone also for a resource without an event, which has no location: UTC, and the sentence names the zone. |
| R3 | Task 17, "Start, follow and answer a run in conversation" | `alone` holds its lock on a connection of its own. On the step's connection a second lock would succeed, and a failed transaction would block the unlock. |
| R4 | Task 17, the same issue | A job that drives the run is not shut out by `alone`. That is no worse than a browser and a job today; the plan says so. |
| R5 | Task 3, "Ask for the agreement in signup's own step" | Whichever of pull request B and `claude/email-in-any-case` merges second also changes that branch's `listhouse` case, which signs up with a `users` list alone. |

R1, R2 and R3 must be criteria, not notes, because a promise of the plan rests on each.

## What else changed between the rounds

Revision `6a5a52d2` holds it whole. The main points: an offer that is off sale comes back through `offer-publishing` (perigrin's decision); a hold of any kind stops the removal of an offer, and the sentence says until when; `submit_step` runs under a lock for each run; a finished run names the workflows it leads to; three steps of `program-location-assignment` read the run they are given and not the latest one.

## Open, for perigrin

- **Signup's review page links a Privacy Policy that does not exist.** The plan asks for agreement to the Terms of Service alone until there is one. Only words in tasks 19 and 22 depend on the answer.

## Rounds

| Round | Revision | A |
|---|---|---|
| 1 | `82cfdd53` | modify |
| 2 | `6a5a52d2` | accept |
