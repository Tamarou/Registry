# ABOUTME: Minute of the crochet:assess session on the plan that templates come from files only, step 9 of the Markdown pages design.
# ABOUTME: Records who sat, each finding as a ledger row, and where each residual went.

# Assessment minute: templates come from files only

**Recommendation: accept.** Two rounds. In round 2 nobody held a blocking finding; B accepted, and A accepted with A7 and A8 folded in, which they are.

Subject: `docs/superpowers/plans/2026-12-26-templates-from-files.md`. Drafter: the session that wrote the plan, so not counted as independent. Participants: A (rendering), B (data and deploy), both on a prototype.

## The three axes

1. **Codebase:** fits. For 167 names in three schemas the same source is compiled with and without the stored rows. Provisioning, health and pages work with the changes, and the release still serving works on the migrated database.
2. **Architecture:** expand, then contract, in two pull requests.
3. **Direction:** nothing in steps 4 to 8 of the design needs the table.

## Ledger

| id | round | class | consequence if it ships | answer | status |
|---|---|---|---|---|---|
| A1, B1 | 1 | blocking | the plan promises that the release before can start again; it refuses a database with a change it does not know | perigrin ruled: forward only. The promise is gone | released, round 2 |
| A2 | 1 | residual | an edit saved since the last deploy vanishes without a word | task 4 also reads the log for a save in the editor | answered |
| A3 | 1 | residual | a page of a built workflow answers 500, as today | left for step 7 of the design | answered |
| A4 | 1 | residual | the editor's tests fail between two tasks | the editor goes first | answered |
| A5, B4 | 1 | residual | files missed | listed in tasks 2 and 3 | answered |
| A6 | 1 | residual | the new test passes on the old code | task 2 says how to see it fail | answered |
| B2 | 1 | residual | "no stored template" is not so while `copy_workflow` copies them | settled by A7's fix | answered |
| B3 | 1 | residual | the precedent named deletes more than it should | the migration is described itself | answered |
| B5 | 1 | residual | pull request 2 breaks provisioning | task 3 tests the application without the table | answered |
| B6 | 1 | residual | the second list is short | extended | answered |
| B7 | 2 | residual | two tests are red between tasks | moved to task 1 | answered |
| B8 | 2 | residual | `clone_schema` is named by mistake | removed | answered |
| A7 | 2 | residual | replacing a tenant's copy of a workflow dies on a duplicate template name | a migration replaces `copy_workflow` with one that copies none | answered |
| A8 | 2 | residual | the test without the table passes only because nothing is linked | the test links registry's steps, as production's are | answered |
