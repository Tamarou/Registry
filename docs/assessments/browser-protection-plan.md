# ABOUTME: Minute of the crochet:assess session on the browser protection plan, step 1 of the Markdown pages design.
# ABOUTME: Records who sat, each finding as a ledger row, and the residuals carried to refinement.

# Assessment minute: the browser protection plan

**Status:** in session.

| | |
|---|---|
| Subject | `docs/superpowers/plans/2026-12-23-browser-protection.md` |
| Approved design it implements | `docs/superpowers/specs/2026-12-23-markdown-pages-design.md`, step 1 |
| Model | opus for every participant, by perigrin's standing instruction |
| Drafter | the session that wrote the plan. It is the author, so it is not counted as independent; statuses below are as participants declare them |

## Who sat

| participant | ids | rounds |
|---|---|---|
| codebase lens | C | 1 |
| architecture, security and direction lens | D | 1 |

Round 1 read `0f6ce512`. Both recommended **modify**.

## Ledger

| id | class | section | consequence if it ships | status |
|---|---|---|---|---|
| C1, D2 | blocking | Task 3 | the "every handler is `ep`" test cannot pass: the app has a `csv` handler (`lib/Registry.pm:256`) | answered in the plan, awaiting release |
| C2 | blocking | Task 8 | `payment-element-stripe-account.t` reads the inline script and would fail while the plan expects a pass | answered, awaiting release |
| C3, D4 | blocking | Review Focus, Task 8 | if our own payment script does not load, the Pay button reloads the page | answered, awaiting release |
| C4 | blocking | Task 9 | the red step cannot be red, and the message buttons call routes that do not exist | answered, awaiting release |
| C5 | blocking | Task 7 | sign-in from a second device could break with every check green | answered, awaiting release |
| C6 | blocking | Task 1 | the stated failure is wrong: `imgs` is 2 | answered, awaiting release |
| D1 | blocking | Goal, Task 4 | later plans would rely on protection this does not give | answered, awaiting release |
| D3 | blocking | Task 5 | the deploy log could say "none" while a tenant's unstamped copy is about to break | answered, awaiting release |
| C7 | residual | Task 4 | the custom-domain rows need a real request: `url->to_abs->host` is undef on a bare controller | carried to refinement |
| C8 | residual | Task 4 | `t/dao/dao-accessor-contract.t` also sends the header and is not listed | carried |
| C9 | residual | Task 4 | an operator acting as a tenant with a canonical domain is redirected to it; the documents should say so | carried |
| C10 | residual | Task 5 | unstamped rows in `registry` | taken up with D3 |
| C11 | residual | Task 5 | a bare `provision` gives the test tenant no template rows | carried |
| C12, D5 | residual | Pull request 2 | the scripts come from a separate static site, so a page can briefly name a file that is not there yet. Check the static address after merging | carried |
| C13 | residual | Task 11 | the policy fixture must also cover contexts a spec makes itself | carried |
| D6 | residual | Task 6 | a crafted name can run script on the people page today; do `confirm.js` and that form first, in pull request 1 | carried |
| D7 | residual | Task 4 | a pending or failed custom domain counts as the platform's address | carried |
| D8 | residual | Task 11 | amend ADR 001 with a dated section; do not rewrite its reasons | carried |
| D9 | residual | Task 2 | record perigrin's agreement to delete `form-builder`, and correct the design's line | carried; perigrin was told on 2026-12-23 and has not yet answered |
