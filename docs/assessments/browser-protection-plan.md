# ABOUTME: Minute of the crochet:assess session on the browser protection plan, step 1 of the Markdown pages design.
# ABOUTME: Records who sat, each finding as a ledger row, and the residuals carried to refinement.

# Assessment minute: the browser protection plan

**Recommendation: accept.** Converged in round 5, at `cce395f5`. No blocking finding is held, none was raised in round 5 and none was promoted.

## The three axes

1. **Codebase:** aligned. Every inline script and event attribute in the templates belongs to a task, and every existing test found to depend on moved code is named.
2. **Architecture:** aligned. It changes ADR 001's script policy in the direction that ADR calls long term, and conflicts with no other decision found.
3. **Direction:** aligned. It is live before tenants can save pages, which the approved design requires.

| | |
|---|---|
| Subject | `docs/superpowers/plans/2026-12-23-browser-protection.md` |
| Approved design it implements | `docs/superpowers/specs/2026-12-23-markdown-pages-design.md`, step 1 |
| Model | opus for every participant, by perigrin's standing instruction |
| Drafter | the session that wrote the plan. It is the author, so it is not counted as independent; statuses below are as participants declare them |

## Who sat

| participant | ids | rounds |
|---|---|---|
| codebase lens | C, CN, CO, CP | 1 to 4 |
| architecture, security and direction lens | D, DN, DO | 1 to 3 |
| fresh reader | F, FN | 2, 3 |
| second fresh reader | G, GN | 3, 4 |
| third fresh reader | H, HN | 4, 5 |
| closing fresh reader | J | 5 |

Round 1 read `0f6ce512`. Both recommended **modify**. Round 2 read `fd98e4f0`: codebase **modify**
(CN1), direction **accept**, fresh reader **modify** (F1). Nobody promoted a
residual. Round 3 read `e51262ca`: direction **accept**, first fresh reader
**accept**, codebase **modify** (CO1), second fresh reader **modify** (G1).
Blocking findings by round: 8, 2, 2. The later four are all tests the plan
missed or could not run as written; none concerns the direction. Round 4 read
`b67396e9`: codebase and second fresh reader **accept**; third fresh reader,
asked to look for unnamed tests in every task, **modify** (H1). The direction
lens and first fresh reader hold nothing and were not resumed. Round 5 read
`cce395f5`: third and closing fresh readers **accept**. The codebase lens and the
second fresh reader had accepted in round 4 and were not resumed, so they did not
read the one-paragraph change to Task 1.

## Ledger

| id | class | section | consequence if it ships | status |
|---|---|---|---|---|
| C1, D2 | blocking | Task 3 | the "every handler is `ep`" test cannot pass: the app has a `csv` handler (`lib/Registry.pm:256`) | released in round 2 at `fd98e4f0` |
| C2 | blocking | Task 8 | `payment-element-stripe-account.t` reads the inline script and would fail while the plan expects a pass | released in round 2 at `fd98e4f0` |
| C3, D4 | blocking | Review Focus, Task 8 | if our own payment script does not load, the Pay button reloads the page | released in round 2 at `fd98e4f0` |
| C4 | blocking | Task 9 | the red step cannot be red, and the message buttons call routes that do not exist | released in round 2 at `fd98e4f0` |
| C5 | blocking | Task 7 | sign-in from a second device could break with every check green | released in round 2 at `fd98e4f0` |
| C6 | blocking | Task 1 | the stated failure is wrong: `imgs` is 2 | released in round 2 at `fd98e4f0` |
| D1 | blocking | Goal, Task 4 | later plans would rely on protection this does not give | released in round 2 at `fd98e4f0` |
| D3 | blocking | Task 5 | the deploy log could say "none" while a tenant's unstamped copy is about to break | released in round 2 at `fd98e4f0` |
| C7 | residual | Task 4 | the custom-domain rows need a real request: `url->to_abs->host` is undef on a bare controller | carried to refinement |
| C8 | residual | Task 4 | `t/dao/dao-accessor-contract.t` also sends the header and is not listed | carried |
| C9 | residual | Task 4 | an operator acting as a tenant with a canonical domain is redirected to it; the documents should say so | carried |
| C10 | residual | Task 5 | unstamped rows in `registry` | taken up with D3 |
| C11 | residual | Task 5 | a bare `provision` gives the test tenant no template rows | carried |
| C12, D5 | residual | Pull request 2 | the scripts come from a separate static site, so a page can briefly name a file that is not there yet. Check the static address after merging | carried |
| C13 | residual | Task 11 | the policy fixture must also cover contexts a spec makes itself | carried |
| D6 | residual | Task 6 | a crafted name can run script on the people page today; do `confirm.js` and that form first, in pull request 1 | carried |
| D7 | residual | Task 4 | a pending or failed custom domain counts as the platform's address | settled at refinement by the plan's author: switching is refused on any host a tenant has claimed, whatever the row's status, except the platform's own base domains, which are always the platform's (chain review, A1) |
| D8 | residual | Task 11 | amend ADR 001 with a dated section; do not rewrite its reasons | carried |
| D9 | residual | Task 2 | record perigrin's agreement to delete `form-builder`, and correct the design's line | perigrin agreed, 2026-12-23 |
| CN1, DN1 | blocking; the direction lens stood aside, knowing of no page that uses such a row | Task 5 | a row whose template file was deleted would not be listed, so the log could say "none" wrongly | released in round 3 at `e51262ca` |
| F1 | blocking | Task 6 | `t/controller/app-layout.t` reads the shell's inline script and would fail from Task 6 on, unnamed | released in round 3 at `e51262ca` |
| CN2 | residual | Task 9 | "Edit Schedule" shows only on a scheduled message, so test one draft and one scheduled | carried to refinement |
| CN3 | residual | Task 9 | "Save Draft" on the compose page does nothing; remove it with the others | carried |
| CN4, F4 | residual | Task 5 | "no import" should be "no deploy" | taken up with CN1 |
| DN2 | residual | Task 8 | only the Stripe form's button starts disabled; `session-checkout/payment` has a second, plain Pay button that must not | carried |
| DN3 | residual | Task 9 | record sending, editing and deleting drafts as separate work, and tell perigrin | perigrin agreed to remove the dead buttons, 2026-12-23 |
| DN4a | residual | after pull request 2 | open `/platform/jobs` too: it gets the same policy and no browser test covers it | carried |
| DN4b | residual | plan 3 | `shipped_slug` must stop reading the `templates` table no later than the first conversion | carried to plan 3 |
| DN4c | residual | plan 5 | serve photos with `nosniff` and a fixed image type | carried to plan 5 |
| F2 | residual | Task 8 | the browser run has no Stripe key, so say how a test reaches the payment form: serve the rendered template through `page.route` | carried |
| F3 | residual | Task 5 | with C11: the test tenant needs `accept_solo` to receive its templates | carried |
| F5 | residual | Pull request 2 | as C12: check the new files answer on the static address | carried |
| F6 | residual | plan for tenants' own components | an operator acting as a tenant sees that tenant's pages on the platform's address | carried |
| CO1 | blocking | Task 6 | `t/controller/workflow-csrf.t` also reads the shell's inline script, and the plan did not name it | released in round 4 at `b67396e9` |
| G1 | blocking; same matter as F2, which its raiser holds residual | Task 8 | the browser tests could not reach a payment form, so they could never pass | released in round 4 at `b67396e9` |
| CO2, FN1b, G4 | residual | Task 5 | `%shipped` must come from every file under `templates/`, not only the names given to an import | carried to refinement |
| DO1, FN1a | residual | Task 5 | mark rows with no file "(no template file)" in the log; for those, confirm nothing renders the row, then leave or delete it | carried |
| G2 | residual | Pull request 2 | as C12 and F5; consider shipping the new script files in pull request 1. Rows carried over by hand must not name files that are not shipped yet | carried |
| G3 | residual | Task 5 | as C11 and F3: use `accept_solo` | carried |
| G5 | residual | Task 4 | return an explicit argument before calling `_host_tenant`, or it recurses on a custom domain | carried |
| H1 | blocking | Task 1 | `t/unit/no-utility-classes.t` would fail once the component is built from elements, unnamed until Task 2 | released in round 5 at `cce395f5` |
| GN1, CP1 | residual | Task 8 | the render helper needs a real run, a dummy publishable key, the app's address on the controller, and the app's own `Content-Security-Policy` on the served page | carried to refinement |
| HN1 | residual | Task 1 | the class checker should read only the component's stylesheet, or a selector in its code would count as a definition | carried to refinement |
| J1 | residual | Task 4 | as C7: send real requests, or set the URL's host too | carried |
| J2 | residual | Task 3 | say where the app records which handlers went through the helper | carried |
| J3 | residual | Task 2 | `utf8-encoding.t` has two harmless uses of `outcome-form`, not one | carried |
| J4 | residual | Task 10 | the dashboard script should run at once, as Task 9 says of its scripts, so a swapped-in page gets its chart | carried |
