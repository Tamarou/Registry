# Browser Protection Implementation Plan

> **For agentic workers:** perigrin has chosen crochet for this plan (2026-12-23): assess it, refine it into a git-zhi milestone, review the chain, then execute. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A script or event attribute written into a Registry page does not run, and acting as another tenant is not honoured on a tenant's address.

**Architecture:** This is step 1 of 9 in the Markdown pages design, and useful without the rest. Every inline script and event attribute moves into files under `public/js/`, with page data passed in `data-*` attributes; then the script policy drops `'unsafe-inline'`. Separately, the page-authority check covers every template handler, and acting as another tenant works only on the platform's own address. Two pull requests, the second after the first has deployed.

**Tech Stack:** Perl 5.42, Object::Pad, Mojolicious, HTMX 2, plain browser JavaScript, `prove`, Playwright.

**Spec:** `docs/superpowers/specs/2026-12-23-markdown-pages-design.md`, sections "Browser protection", "Which pages" (its last paragraph) and "Storing pages" ("Rows edited today").

> **Refined 2026-12-23** into the git-zhi milestone `browser-protection`, whose issues are newer than this plan where they differ. The main difference is three pull requests, not two: the checks (with `confirm.js` and its forms), then the script files alone, then the pages that use them. Production serves scripts from a separate site, so the files must be there first.

## Where this sits

The design is nine separate pieces of work. Each gets its own plan, written when the one before has landed, because each settles names the next depends on:

1. **Browser protection (this plan)**
2. Parser and checker
3. Rendering, contracts and storage, proven on two pages
4. The page editor
5. Photos
6. A tenant's own styles
7. Workflows tenants build
8. Converting the remaining pages
9. Stop running `.ep` from the database

#576 starts after 9.

## What this does not stop

Later plans must not assume more than the goal says. HTML that gets into a page can still, without any script:

- send HTMX requests as the person viewing it, through attributes such as `hx-post` and `hx-headers`. On the platform's own address, for an operator, that includes acting as another tenant;
- send a form to another site.

**The Markdown format closes this for tenant text, by refusing raw HTML (plan 2).** That refusal is needed for its own sake and must not be relaxed because this policy exists. Also still open is one tenant's subdomain planting a cookie for the platform's address; see "Not in this plan".

## Global Constraints

- **100% pass rate, pristine output.** No skips, no TODO tests, no new warnings.
- **No mocks of Registry's own code.** Third-party HTTP (Stripe) only. Never a live Stripe key.
- **No SQL outside `lib/Registry/DAO/`**, `lib/Registry/DAO.pm`.
- **No migrations** are needed. If a task seems to need one, stop and report.
- **Behaviour does not change,** except where a task says so. A script moved to a file does what it did inline, with the same words in its messages.
- **How a page script is written.** One file per behaviour in `public/js/pages/`. Wrapped in a function that runs at once, so HTMX can load it twice on one page without redeclaring anything. No `innerHTML`, `outerHTML`, `insertAdjacentHTML`, `document.write`, `eval`, `new Function`, or `onclick`-style properties. Data comes from `data-*` attributes, never from script text.
- **How a page loads it.** `<script src="<%= static_url %>/js/pages/NAME.js"></script>` where the inline script was, with no `defer` or `async`, so the page's elements exist and order is kept.
- **Every new file starts with two `ABOUTME:` lines** (`//` in JavaScript).
- **User-facing text says "tenant", never "studio".** "Platform web component", never "widget".
- **Environment:** `bash -ic` so pvm's perl is found, plus `PATH=/usr/lib/postgresql/16/bin:$PATH LANG=C.UTF-8 EMAIL_SENDER_TRANSPORT=Test STRIPE_SECRET_KEY=ci_placeholder_not_a_stripe_key`. `t/service/stripe-async-bug.t` needs live Stripe; it is the only allowed local failure.
- **One Perl test:** `carton exec prove -lv t/path/file.t`. **All:** `carton exec prove -lr -j3 t/`.
- **One browser test:** `PW_CHROMIUM_PATH=/opt/pw-browsers/chromium npx playwright test <spec> --project=chromium --trace off`.
- **Commits** end with the session's attribution lines. Merge commits, never squash. perigrin approves each merge.

## Review Focus

Most likely to bite first. Each is pinned by a test in the task named.

- **A name with an apostrophe** (`O'Brien`) in a confirmation message. Today it breaks the inline script, so the deactivate form submits without asking. It must ask, showing the name as written. (Task 6)
- **A page reached by an HTMX swap,** not a full load: its script must still run, and running twice must not send anything twice. (Task 8, for the payment page)
- **A tenant's custom domain when the domain lookup fails:** acting as another tenant must be refused, not allowed. (Task 4)
- **A template row edited in production** that still holds an inline script: it would silently stop working once the policy changes. It must be named in the deploy log first. (Task 5)
- **A payment script that fails to load,** Stripe's or ours: the form has no address of its own, so the browser would reload the page and lose the person's place. Its button must stay disabled until the script is ready. (Task 8)

## File Structure

| File | Responsibility |
|---|---|
| `public/js/components/workflow-progress.js` | progress bar, built from elements and text |
| `public/js/csrf.js` | puts the CSRF token in forms and HTMX requests |
| `public/js/confirm.js` | asks before submitting a form with `data-confirm` |
| `public/js/pages/passkeys.js` | passkey sign-in and registration |
| `public/js/pages/magic-link-poll.js` | waits for a magic link to be opened |
| `public/js/pages/stripe-payment.js` | the payment form on three pages |
| `public/js/pages/compose-message.js`, `inbox.js` | the message pages |
| `public/js/pages/repeat-rows.js` | add and remove rows cloned from a `<template>` |
| `public/js/pages/slug-from-name.js` | fills a slug from a name |
| `public/js/pages/choose-locations.js`, `configure-location.js` | enable the button when the form is ready |
| `public/js/pages/signup-review.js`, `landing.js`, `admin-dashboard.js` | those three pages |
| `t/unit/no-inline-scripts.t` | no inline script, event attribute or HTML-building script anywhere |
| `t/playwright/browser-protection.spec.js` | the behaviour in a real browser |

---

# Pull request 1: the checks

### Task 1: The progress bar shows step names as text

**Files:**
- Modify: `public/js/components/workflow-progress.js` (`render`)
- Test: `t/playwright/browser-protection.spec.js` (create); `t/unit/no-utility-classes.t`; existing `t/frontend/workflow-progress.t`, `t/frontend/js-fixes.t`

**Interfaces:**
- Consumes: the attributes `layouts/workflow` writes: `data-current-step`, `data-total-steps`, `data-step-names`, `data-step-urls`, `data-completed-steps`.
- Produces: the same element, classes and `workflow-navigation` event as now.

A tenant's admin types step names in the workflow builder, and the component joins them into HTML.

- [ ] **Step 1: Write the failing browser test**

```js
const { test, expect } = require('./fixtures/base');

test('a step name is shown as text, never run as HTML', async ({ page }) => {
  await page.goto('/tenant-signup');
  const seen = await page.evaluate(async () => {
    await import('/js/components/workflow-progress.js');
    window.ran = false;
    const el = document.createElement('workflow-progress');
    el.setAttribute('data-total-steps', '2');
    el.setAttribute('data-current-step', '2');
    el.setAttribute('data-step-names', '<img src=x onerror="window.ran=true">,Two');
    el.setAttribute('data-step-urls', '/one"onmouseover="window.ran=true,');
    document.body.append(el);
    await new Promise((r) => setTimeout(r, 300));
    const root = el.shadowRoot;
    return { ran: window.ran, imgs: root.querySelectorAll('img').length,
             name: root.querySelector('.step-name').textContent,
             label: root.querySelector('.step').getAttribute('aria-label'),
             handler: root.querySelector('.step').hasAttribute('onmouseover') };
  });
  expect(seen).toEqual({ ran: false, imgs: 0, handler: false,
    name: '<img src=x onerror="window.ran=true">',
    label: 'Go to completed <img src=x onerror="window.ran=true">' });
});
```

- [ ] **Step 2: Run it.** Expected: FAIL, with `ran` true and `imgs` 2.
- [ ] **Step 3: Rebuild `render()`** with `document.createElement`, `textContent` and `setAttribute`. The stylesheet goes in a `<style>` element through `textContent`. Use `replaceChildren` on the shadow root. Only give a step an `href` when `new URL(stepUrl, location.href).origin === location.origin`.
  `t/unit/no-utility-classes.t` ("script-toggled classes stay defined") will then see the component's class names and fail, because it looks for them only in `app.css`. They are styled inside the component. Change the test to accept a class that the same script's own stylesheet defines, and add a case showing that a class defined in neither place still fails. Do not add the component's rules to `app.css`.
- [ ] **Step 4: Run** the browser test, `t/unit/no-utility-classes.t`, `t/frontend/workflow-progress.t`, `t/frontend/js-fixes.t` and `t/playwright/workflow-layout-visual.spec.js`. Expected: PASS.
- [ ] **Step 5: Commit** `Show workflow step names as text`

### Task 2: Remove the unused form-builder component

**Files:**
- Delete: `public/js/form-builder.js`, `templates/outcome-form.html.ep`
- Modify: `docs/design-system.md` (the "Form Builder Component" section), `t/unit/no-utility-classes.t` (its list entry), `t/security/rate-limiting.t` (use `/js/theme.js` as the script asset)
- Test: `t/unit/no-inline-scripts.t` (create)

No template includes `outcome-form`, and nothing else loads the component. The design said to fix it; removing it is less code and leaves nothing to get wrong. The `/outcome/*` routes stay: `t/integration/utf8-encoding.t` uses one.

- [ ] **Step 1: Write the failing test** in `t/unit/no-inline-scripts.t`

```perl
subtest 'no script of ours builds HTML from strings or runs text as code' => sub {
    my @hits;
    for my $file ( path('public/js')->list_tree->grep(qr/\.js\z/)->grep( sub { !m{/vendor/} } )->each ) {
        my $n = 0;
        for my $line ( split /\n/, $file->slurp('UTF-8') ) {
            $n++;
            push @hits, "$file:$n"
              if $line =~ /\b(?:innerHTML|outerHTML)\s*\+?=|insertAdjacentHTML|document\.write|\beval\s*\(|new\s+Function\b|\.on[a-z]+\s*=[^=]/;
        }
    }
    is "@hits", '', 'none found';
};
```

- [ ] **Step 2: Run it.** Expected: FAIL naming `public/js/form-builder.js`. If it names any other file, fix that file in this task too.
- [ ] **Step 3: Delete the two files** and update the three that name them. Confirm with `git grep -n 'form-builder\|outcome-form' -- lib templates public t`: only the CSS comment and the unrelated `div` in `utf8-encoding.t` remain.
- [ ] **Step 4: Run** the new test, `t/unit/no-utility-classes.t`, `t/security/rate-limiting.t`. Expected: PASS.
- [ ] **Step 5: Commit** `Remove the unused form-builder component`

### Task 3: The page-authority check covers every template handler

**Files:**
- Modify: `lib/Registry.pm` (the block after `plugin('Mojolicious::Plugin::DBTemplates')`)
- Test: `t/security/page-authority-every-handler.t` (create)

**Interfaces:**
- Consumes: `Registry::Guard::page_authority($name)`, `$c->page_requires($guard)`.
- Produces: `$app->add_page_handler( $name => $code )`, an app helper that registers a template handler with the check around it. Plan 3's Markdown handler must be registered through it.

Today the check wraps the `ep` handler only, so a page served by another handler would skip it.

- [ ] **Step 1: Write the failing test.** With a real app and database:
  - register a handler with `$app->add_page_handler( probe => sub ( $r, $c, $output, $options ) { $$output = 'PROBE' } )`;
  - rendering `platform-tenants/index` with `handler => 'probe'`, as a visitor, gives 403 and a body without `PROBE`;
  - as an admin of the platform tenant, the same render gives 200 and `PROBE`;
  - an unlisted name, `probe/open`, gives 200 and `PROBE` to a visitor;
  - every handler in `$app->renderer->handlers` was registered through the helper, except `epl` and `csv`. A handler added any other way fails the test with its name.
- [ ] **Step 2: Run it.** Expected: FAIL, no helper `add_page_handler`.
- [ ] **Step 3: Implement.** Move the existing wrapper's body into the helper, and register the `ep` handler through it. Two handlers are left alone, by name and with the reason in a comment: `epl` compiles what `ep` hands it and nothing selects it by name, and `csv` writes data from the stash and never reads a page.
- [ ] **Step 4: Run** it with `t/security/page-authority-declared.t`, `t/security/tenant-authored-slug-gains-nothing.t`, `t/controller/forbidden-page.t`. Expected: PASS.
- [ ] **Step 5: Commit** `Check page authority for every template handler`

### Task 4: Acting as another tenant works only on the platform's address

**Files:**
- Modify: `lib/Registry.pm` (the `tenant` helper), `docs/specs/custom-domains.md` ("Tenant Resolution Priority Chain"), `docs/architecture/workflows.md` (the paragraph naming the header), `docs/operations/platform-tenant-bootstrap.md` (section 7)
- Test: `t/security/tenant-header-auth.t`

**Interfaces:**
- Produces: `method _host_tenant ($c)`, returning a list `($slug, $source)`. `$slug` is the tenant the request's host names, or undef; `$source` is `'subdomain'`, `'domain'`, `'none'`, or `'unknown'` when the domain lookup failed.

The platform's own address is a host that names no tenant, or names `registry`. An operator can act as any tenant, so a script on one tenant's page must not be able to ask for another.

- [ ] **Step 1: Write the failing subtests.** Create a second tenant `host_tenant` with a schema and a verified custom domain `host-tenant.example`. The person is a platform admin with a session, asking for `target_tenant`, by header and then by cookie:

| Host | Expected `$c->tenant` |
|---|---|
| `localhost` | `target_tenant` |
| `host_tenant.localhost` | `host_tenant` |
| `host-tenant.example` | `host_tenant` |
| a verified custom domain of `registry` | `target_tenant` |
| `host-tenant.example`, with `registry.tenant_domains` renamed for the test so the lookup fails | not `target_tenant` |

  Also: a member of both tenants, who is not an operator, gets the same results on the first three hosts.

- [ ] **Step 2: Run it.** Expected: FAIL on the tenant hosts, which return `target_tenant`.
- [ ] **Step 3: Implement.** Move the subdomain and custom-domain lookups into `_host_tenant`. In the helper, work out the host's tenant first, and read the header or cookie only when `$slug` is undef or `registry` and `$source` is not `unknown`. Keep the existing order of an explicit argument first, the connector and sessionless exclusions, and the missing-schema fallback for subdomains only. Look the domain up once per request.
- [ ] **Step 4: Run** `t/security/`, `t/controller/guard-predicates.t`, `t/controller/people-finances.t`, `t/controller/platform-fee-refund-exception.t`, `t/controller/tenant-resolution.t`, `t/controller/tenant-create-session.t`, `t/controller/location.t`, `t/controller/metering-run-started-by.t`, `t/controller/workflow-can-run-gate.t`, `t/controller/mcp-endpoint.t`, `t/controller/oauth-authorize.t`, `t/controller/oauth-metadata.t`. Expected: PASS. A test that used the header on a tenant host was relying on the hole: move it to `localhost`, and say so in the commit.
- [ ] **Step 5: Update the three documents** to say the header and cookie work only on the platform's own address.
- [ ] **Step 6: Commit** `Honour tenant switching only on the platform's address`

### Task 5: The deploy log names template rows someone has edited

**Files:**
- Modify: `lib/Registry/DAO/Template.pm`, `lib/Registry/Command/template.pm` (`load`, after `refresh_tenant_copies`)
- Test: `t/dao/template-edited-rows.t` (create)

**Interfaces:**
- Produces: `Registry::DAO::Template->edited_rows( $db, \%shipped )`, where `%shipped` has a key for each template file's name, returning a list of `{ schema => $slug, name => $name, inline_script => 0|1 }` sorted by schema then name: every stored row, in `registry` and each tenant, that a deploy's import will not bring up to date. Later plans use it before converting each page.

An edited row keeps its old text, and so does a tenant's copy with no import stamp, even one nobody edited. If that text has an inline script, the new policy stops it without a word. Nobody can query production's database from a session, but its deploy log can be read.

- [ ] **Step 1: Write the failing test.** Import templates, provision a tenant, then:
  - with nothing edited, `edited_rows` is empty;
  - change `registry`'s `auth/login` to contain `<script>alert(1)</script>`, and the tenant's `location-management/list-or-create` to plain text. Expect exactly those two, with `inline_script` 1 and 0;
  - a tenant row with no stamp is listed whether or not it equals `registry`'s row, because no deploy will refresh it;
  - a row that matches its stamp but whose template file is gone is listed, in `registry` and in the tenant: nothing updates it either;
  - a `<script src="...">`, and a `<script type="application/ld+json">`, are not inline scripts; an `onclick="..."` is;
  - running `template import registry` prints `edited template: registry auth/login (has an inline script)` and `edited template: <tenant> location-management/list-or-create`.
- [ ] **Step 2: Run it.** Expected: FAIL, no method `edited_rows`.
- [ ] **Step 3: Implement.** Reuse the class's `_sha` and the schema loop of `refresh_tenant_copies`. That loop covers tenants only, so add `registry`. A row is listed when its content does not match its `imported_sha256`, when it has no `imported_sha256`, or when `templates/` has no file of its name. The caller passes the names of the shipped files, so the method reads no disk: `edited_rows( $db, \%shipped )`.
- [ ] **Step 4: Run** it with `t/dao/template-tenant-refresh.t`. Expected: PASS.
- [ ] **Step 5: Commit** `Name edited template rows when templates are imported`

**After pull request 1 deploys:** read the deploy log. Any row marked `has an inline script` is carried over by hand, with perigrin, before pull request 2 merges. With none, go on. Read it again after pull request 2 deploys, since a row can be edited in between.

---

# Pull request 2: no inline scripts

Tasks 6 to 10 each remove inline scripts and leave every page working under today's policy. Task 11 changes the policy.

### Task 6: The shell's scripts, and asking before a risky action

**Files:**
- Create: `public/js/csrf.js`, `public/js/confirm.js`
- Modify: `templates/layouts/app.html.ep`, `templates/admin/domains/_row.html.ep`, `templates/template-editor/editor.html.ep`, `templates/user-creation/index.html.ep`
- Test: `t/playwright/browser-protection.spec.js`, `t/controller/confirm-actions.t` (create), `t/controller/app-layout.t`, `t/controller/workflow-csrf.t`

**Interfaces:**
- Produces: `<form data-confirm="question">`. `confirm.js` listens for `submit` on `document` in the capture phase, so it also covers forms HTMX adds later. A "no" calls `preventDefault` and `stopImmediatePropagation`. It ignores forms without the attribute. Later pages use this instead of an event attribute.

- [ ] **Step 1: Write the failing tests.**
  - Perl: the people page's deactivate form for a person named `O'Brien "Bo" <b>` has a `data-confirm` that reads, once parsed, `O'Brien "Bo" <b> will no longer be able to sign in. Their attendance records and the classes they taught are kept. Continue?`, and no `onsubmit`. The domain row's reads `Remove domain <name>? This cannot be undone.` The template editor's reads `Revert to default content? Your changes will be lost.`
  - Browser: with a dialog handler that dismisses, submitting the deactivate form for `O'Brien` sends no request; accepting sends one. A form added to the page afterwards asks as well.
  - Browser: a form added by an HTMX swap contains a `csrf_token` field.
- [ ] **Step 2: Run them.** Expected: FAIL, no `data-confirm`.
- [ ] **Step 3: Implement.** Move the layout's inline script unchanged into `csrf.js`. Load both files where that script was, before `nav-sheet.js`.
  Two existing tests read the shell's inline script and will fail. `t/controller/workflow-csrf.t` finds two of its strings in the signup page: change it to check that the page loads `csrf.js`. `t/controller/app-layout.t` finds four: change it to check that the page loads `csrf.js` and `confirm.js` before `nav-sheet.js`, and that `public/js/csrf.js` holds those four strings.
- [ ] **Step 4: Run** both, with `t/controller/app-layout.t`, `t/controller/workflow-csrf.t`, `t/playwright/shell.spec.js` and `t/playwright/custom-domains.spec.js`. Expected: PASS.
- [ ] **Step 5: Commit** `Move the shell's scripts to files and ask with data-confirm`

### Task 7: Sign-in

**Files:**
- Create: `public/js/pages/passkeys.js`, `public/js/pages/magic-link-poll.js`
- Modify: `templates/auth/login.html.ep`, `templates/auth/register-passkey.html.ep`, `templates/auth/magic-link-sent.html.ep`
- Test: `t/playwright/browser-protection.spec.js`; existing `t/playwright/passkeys.spec.js`, `t/playwright/auth-journeys.spec.js`

`passkeys.js` holds the shared `b64urlToBuf`, `bufToB64url` and `postJson` once. It sets up sign-in when `#passkey-login-btn` exists and registration when `#register-passkey-btn` does. `magic-link-poll.js` already reads its token from `#poll-target`.

- [ ] **Step 1: Write the missing browser test,** since no spec covers the polling: answer `/auth/magic/poll/*` with `{"status":"verified"}` and expect one POST to `/auth/magic/poll/<hash>/complete` carrying `csrf_token`. Run it and the two existing specs. Expected: PASS on the inline version.
- [ ] **Step 2: Move the scripts** and load the files.
- [ ] **Step 3: Run the specs again.** Expected: PASS, unchanged. Then put a `throw` on the first line of each file in turn and confirm a test fails: `passkeys.spec.js` for the first, the new test for the second. Remove both.
- [ ] **Step 4: Commit** `Move the sign-in scripts to files`

### Task 8: Payment

**Files:**
- Create: `public/js/pages/stripe-payment.js`, `t/playwright/render_payment_page.pl`
- Modify: `templates/session-checkout/payment.html.ep`, `templates/in-studio-booking/payment.html.ep`, `templates/entitlement-change/pay.html.ep`
- Test: `t/controller/payment-page-data.t` (create), `t/controller/payment-element-stripe-account.t`, `t/playwright/browser-protection.spec.js`, `t/playwright/payment-smoke.spec.js`

**Interfaces:**
- Consumes: `form#payment-form` with `data-publishable-key`, `data-stripe-account`, `data-client-secret`, `data-return-url`, and `#payment-element`.

- [ ] **Step 1: Write the failing tests.**
  - Perl, for each of the three pages at its payment step (reuse the setup in each workflow's existing payment test): the form carries the four attributes, with the values the inline script had, and the page has no inline script.
  - The browser cases cannot get a payment form from the running server: it makes one only after Stripe creates a payment, and the browser run has no Stripe key. So `render_payment_page.pl <template>` prints one of the three real templates, in its real layout, rendered with a `step_data` hash the way `t/controller/payment-element-stripe-account.t` ("hostile account value is escaped") does, plus a `fragment` option that leaves the layout off. The spec serves that HTML at an address on the app's own origin through `page.route`, for the full load and the HTMX swap. Run each case for all three templates.
  - Browser, with `https://js.stripe.com/v3/` answered by a stub that records its calls: `Stripe` receives the key and `{ stripeAccount }`, `elements` receives the client secret, and submitting calls `confirmPayment` once with the return URL. Load the same page through an HTMX swap, submit, and `confirmPayment` is again called once.
  - Browser, with `/js/pages/stripe-payment.js` blocked: the button is disabled, and pressing Enter in the form sends nothing.
  - Browser, with Stripe's address blocked: the page shows `The payment form could not load. Reload the page to try again.` in `role="alert"`, and its button is disabled.
- [ ] **Step 2: Run them.** Expected: FAIL.
- [ ] **Step 3: Implement.** The templates render the button `disabled`, and the script enables it once Stripe's form is mounted. Mark the form with `data-ready` once set up, and return early if it is there. A `confirmPayment` error still uses `alert`, as now.
- [ ] **Step 4: Run** all three, and each workflow's existing payment tests. `t/controller/payment-element-stripe-account.t` reads the account out of the inline script's text and will fail: change those assertions to read `data-stripe-account`, and keep its hostile-account case, now proving the value is escaped in the attribute. Expected: PASS.
- [ ] **Step 5: Commit** `Move the payment script to one file`

### Task 9: Messages, and forms that change as you fill them in

**Files:**
- Create: `public/js/pages/compose-message.js`, `inbox.js`, `repeat-rows.js`, `slug-from-name.js`, `choose-locations.js`, `configure-location.js`, `signup-review.js`, `landing.js`
- Modify: `templates/messages/{compose,parent_inbox,show}.html.ep`, `templates/tenant-signup/{users,review}.html.ep`, `templates/workflow-creation/info.html.ep`, `templates/program-location-assignment/{choose-locations,configure-location}.html.ep`, `templates/index.html.ep`
- Test: `t/playwright/browser-protection.spec.js`; existing `t/playwright/tenant-team.spec.js`, `tenant-signup.spec.js`, `jordan-landing-journey.spec.js`

**Interfaces:**
- Produces: `repeat-rows.js`, which works on any element with `data-repeat`:
  - `<template data-row>` inside it holds one row, with `__INDEX__` in ids, names and `for`, and `__NUMBER__` (index plus one) in text;
  - `[data-add-row]` adds a row at the end of `[data-rows]`, and `[data-remove-row]` removes the `[data-row-item]` it is in;
  - `data-next-index` holds the next index and only goes up, so a removed row's index is never reused.

- [ ] **Step 1: Write the failing browser tests.**
  - Team page: add two members, remove the first added, add another. The field names are unique, and submitting stores the two that remain.
  - Workflow builder: add two steps, remove one, submit. The review page lists the steps that remain. Typing a name fills an empty slug.
  - Message page: a draft shows staff no "Send Now", "Edit", "Edit Schedule" or "Delete Draft".
  - Compose: choosing "session" shows only the session field, and submitting without one asks for it.
- [ ] **Step 2: Run them.** Expected: the message page test fails. The others may pass already; they guard the move.
- [ ] **Step 3: Move the scripts.** In `messages/show`, remove the script and the buttons it serves, and add no file: they call `POST /messages/:id/send`, `DELETE /messages/:id` and `/messages/:id/edit`, and Registry has none of those routes, so they have never worked. Building them is separate work. In `signup-review.js`, drop the `FormData` that is built and never sent. In `compose-message.js`, set the placeholder line through `textContent`. The two location scripts and `signup-review.js` wait for `DOMContentLoaded` today; in a file loaded after the form they run at once.
- [ ] **Step 4: Run** those tests and `t/controller/workflow-builder.t`, `t/controller/message*.t`. Expected: PASS.
- [ ] **Step 5: Commit** `Move the message and form scripts to files`

### Task 10: The admin dashboard

**Files:**
- Create: `public/js/pages/admin-dashboard.js`
- Modify: `templates/admin-dashboard/dashboard-overview.html.ep`
- Test: existing `t/playwright/admin-dashboard.spec.js`, `t/playwright/jordan-admin-dashboard.spec.js`

- [ ] **Step 1: Add the missing cases** to `admin-dashboard.spec.js`: each of the three chart buttons requests its period; "Message Parents" opens the form and "Cancel" closes and clears it; "Export Data" opens its menu, and clicking elsewhere closes it. Run them. Expected: PASS on the inline version.
- [ ] **Step 2: Move the script.** Replace the six `onclick` attributes with `data-chart-period="week|month|quarter"`, `data-open-bulk-message`, `data-close-bulk-message` and `data-toggle-export`. The "click elsewhere" check uses `closest('[data-toggle-export]')` in place of reading the button's `onclick`. HTMX can load this page twice, so set the five-minute refresh and the document listeners up once per page load.
- [ ] **Step 3: Run** both specs. Expected: PASS.
- [ ] **Step 4: Commit** `Move the admin dashboard's script to a file`

### Task 11: The browser refuses inline scripts

**Files:**
- Modify: `lib/Registry.pm` (the `$csp` list), `docs/decisions/001-security-middleware-architecture.md` (the policy shown, the reason for `unsafe-inline`, the consequence, and the nonce alternative)
- Test: `t/unit/no-inline-scripts.t`, `t/security/self-hosted-scripts.t`, `t/playwright/browser-protection.spec.js`, `t/playwright/fixtures/base.js`

**Interfaces:**
- Produces the policy later plans rely on: `script-src 'self' js.stripe.com` plus the static address when set, `object-src 'none'`, `base-uri 'none'`. `style-src` keeps `'unsafe-inline'`.

- [ ] **Step 1: Write the failing tests.**
  - `no-inline-scripts.t`, over every template: no `<script>` without `src`, unless its type is `application/ld+json`; no attribute matching `/\son[a-z]+\s*=/`; no `javascript:`; no `hx-on`; no `hx-vals` or `hx-headers` starting `js:`; no `hx-trigger` with a `[` filter. Each failure names the file and line.
  - `self-hosted-scripts.t`: `script-src` has no `'unsafe-inline'`; `object-src 'none'` and `base-uri 'none'` are present. The logo's own policy is unchanged.
  - Browser: put `<script>window.ran = 1</script>` and `<img src=x onerror="window.ran = 1">` into a page's HTML with `page.route`, keeping the real headers. `window.ran` stays undefined.
  - `fixtures/base.js`: every test fails if the page fires `securitypolicyviolation` for a script, unless the test says it expects one. This makes the whole browser suite the check that nothing was missed.
- [ ] **Step 2: Run them.** Expected: the first passes after Tasks 6 to 10, or names what they missed; the policy tests fail.
- [ ] **Step 3: Change the policy** and bring ADR 001 up to date: scripts come from files, so no nonce is needed.
- [ ] **Step 4: Run everything:** the full Perl suite and the full Playwright suite in Chromium. Expected: PASS apart from `t/service/stripe-async-bug.t`.
- [ ] **Step 5: Commit** `Refuse inline scripts`

**After pull request 2 deploys:** open the public site and the sign-in page in production with a browser and confirm no policy errors. Check the log for new errors.

## Not in this plan

- Inline styles stay allowed: the templates use many, and Markdown pages cannot contain any.
- The `as-tenant` cookie keeps its name. Before tenants can run their own scripts, it and the session cookie need the `__Host-` prefix, so that one tenant's subdomain cannot plant them for the platform's address. That belongs with the sandboxed frame work.
