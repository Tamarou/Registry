# ABOUTME: Minute of the crochet:assess session on the page parser plan, step 2 of the Markdown pages design.
# ABOUTME: Records who sat, each finding as a ledger row, and the residuals carried to refinement.

# Assessment minute: the page parser plan

**Recommendation: accept.** Three rounds. In round 3 three participants accepted; the fourth raised one clause (B1) and accepted once it was corrected, which it is in the commit that adds this minute. That edit had no further round.

## The three axes

1. **Codebase:** aligned. The six install lists in CI, both Docker stages, the snapshot change and the shared `perl-local` artifact were checked. No guard in `t/unit` conflicts with the planned files.
2. **Architecture:** aligned. No SQL, no web code and no other Registry module. Tests are real.
3. **Direction:** aligned. Five shipped pages were written in the format on paper: two fit as forms, and three need a platform web component, as the design intends.

| | |
|---|---|
| Subject | `docs/superpowers/plans/2026-12-24-page-parser.md` |
| Revisions read | `307a9bb1`, `a5d61237`, `516c5186` |
| Model | opus for every participant |
| Drafter | the session that wrote the plan, so not counted as independent |
| Spec check | `paad` is not installed; the participants covered contradictions, ambiguity and security |

| Participant | Ids | Rounds | Last word |
|---|---|---|---|
| format and tests | A | 1 to 3 | accept |
| fit: codebase and later steps | B | 1 to 3 | accept |
| fresh reader | C | 2, 3 | accept |
| second fresh reader | D | 3 | accept once D1 is fixed |

## Blocking findings, all answered

| Id | Section | Finding | Answer |
|---|---|---|---|
| A1 | Task 4 | The specification's short and JSON examples hold different data | test each exactly; pairs of our own for "same data" |
| A2 | Task 4 | Its chart, quiz and question examples were not in the saved text | save 5.1 to 5.13 |
| A3, C1 | Task 7 | The document's examples cannot all pass, nor each show its code under one contract | marked examples; several contracts; long ones excused |
| A4 | Task 4 | A field outside a form is our decision, not the design's | recorded in the design as the author's call |
| A5, A7 | The data | CommonMark reports wrong lines inside some paragraphs | count breaks from the paragraph's first line, or give a range. Tried on 200,000 random pages: none wrong |
| A6 | Task 2 | Some address forms are never links | the test names two forms, and bare addresses apart |
| A8 (promoted by B) | Task 2 | `![Kids](my photo)` becomes text with no error | text holding `](` is an error |
| B1 | Task 6 | The example contract could not be met | `required` on a component; `must_have` is gone |
| B2 | Task 4 | `select-multi` has no place for a label either | named, and corrected in the design |
| B3 | Task 6 | Required fields split over two forms would pass, and no such form can be sent | the contract is by form |
| B4 | Task 3 | A choice's value had no grammar | given, with shipped values tested |
| B5 | Task 6 | A form with no fields could not be required | `required` on a form |
| D1 | Task 6 | No value has the wrong type for `text` | the other four types |

## Residuals, carried to the issues

| For | What |
|---|---|
| Library | Add `t/page-format` to the `Makefile`'s list. Load `CommonMark` in CI's `docker-image` check. `docs/TECHNICAL.md` needs the library too. |
| Markdown | A `===` heading has a range only when its lines are not explained. The `](` message also covers brackets and quotes, and an escaped `\[x\](y)`. `linebreak` reports line 0. Say what a level of nesting is: one quote, list, or inline span. `<b>x</b>` gives one error, not two. `{{` in a link or image title is an error. A block cut off by the end of its quote or list is unclosed; the rule for telling is in the report. |
| Line | `max_length=80` and `Max=5` are unknown keys, not words. |
| Forms | `{{` in the button text is an error. The opening line has lost its backslashes, so say so when quotes break it. JSON: a repeated key is an error, the line is worked out from the offset, and no server path is shown. A number is a plain decimal, not `inf` or `1e999`. A checkbox's default is kept as 1 or 0. |
| Components | A value in a heading or option counts as used on the page. |
| Check | A field or form whose own line has an error is not also reported missing. An unknown form's fields are not reported one by one. The one nearest-name function is shared with forms. |
| Documentation | A component with fields brings its own form. A step that reads bracketed names needs a component or flat names. |
| Step 3 | A default for a named list can only be checked where the list is known. |
| Refinement | Split the Markdown task (text, values and HTML; then links, images and limits) and the forms task (short form; then JSON and the examples). |

## Not examined

A real Docker build, macOS, versions of libcmark other than 0.30.2, and prototypes of the form, component and check modules.
