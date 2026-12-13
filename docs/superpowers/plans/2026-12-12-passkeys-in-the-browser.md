# Passkeys in the Browser Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make passkey registration and passkey sign-in work in the browser, including sign-in for the MCP connector's OAuth consent.

**Architecture:** Inline scripts in two templates drive `navigator.credentials` against the existing `/auth/webauthn/*` endpoints. A Perl test runs the first real ceremony on the server, and a Chromium Playwright spec with a virtual authenticator runs it in a browser.

**Tech Stack:** Perl 5.42 / Mojolicious / Object::Pad, CryptX (`Crypt::PK::ECC`), CBOR::XS, Playwright (Chromium CDP `WebAuthn` domain).

**Spec:** `docs/superpowers/specs/2026-12-12-passkeys-in-the-browser-design.md`

## Global Constraints

- No new dependencies, Perl or JS.
- Scripts POST JSON with `Content-Type: application/json`; `/auth/webauthn/*` is CSRF-exempt (`lib/Registry.pm:1025`).
- Every file keeps its two `ABOUTME:` lines, updated when they become false.
- Run Perl tests with `carton exec -- prove -l <file>` under perl 5.42 (`/Users/perigrin/.plenv/versions/5.42.0/bin` first on PATH).

## Review Focus

1. A server on a non-default port (`localhost:3001` in Playwright, any dev box): the WebAuthn origin must carry the port, or every ceremony fails. Pinned in Task 1.
2. A browser without `PublicKeyCredential`: the login page shows no passkey button and the magic-link form still works. Pinned in Task 3 (existing hidden-by-default test becomes conditional).
3. Passkey sign-in with an empty email field: the page asks for an email and makes no request. Pinned in Task 3.
4. The user cancels the browser prompt (`NotAllowedError`): the page shows a message and stays usable. Pinned in Task 3 by removing the virtual authenticator's credentials and asserting the message.
5. A deactivated account signing in with a passkey gets the server's 403 message shown, not a redirect. Covered by the existing `_login_allowed` check; Task 3's spec asserts the message for a deactivated user.

---

### Task 1: A real ceremony on the server, and an origin that keeps the port

**Files:**
- Create: `t/lib/Test/Registry/Passkey.pm`
- Create: `t/controller/webauthn-ceremony.t`
- Modify: `lib/Registry/Controller/Auth.pm:353-367` (`$build_webauthn`)

**Interfaces:**
- Produces: `Test::Registry::Passkey->new(origin => $origin, rp_id => $rp_id)` holding a P-256 key, with `->attestation($options)` returning `{ id, rawId, type => 'public-key', response => { clientDataJSON, attestationObject } }` (base64url, `fmt => 'none'`) and `->assertion($options)` returning `{ id, rawId, type, response => { clientDataJSON, authenticatorData, signature } }`. Sign count increments on each assertion.

- [ ] **Step 1: Write the failing test** `t/controller/webauthn-ceremony.t`, with requests sent to `Host: localhost:3001`:
  - `subtest 'a passkey registers and then signs in'`: sign in by magic link, `register/begin`, `register/complete` with `->attestation` → 200 with an `id`; log out; `auth/begin` with the email, `auth/complete` with `->assertion` → 200, `ok => 1`, and `GET /` is signed in.
  - `subtest 'the sign count is stored'`: a second assertion succeeds and the passkey row's `sign_count` is 2.
  - `subtest 'an assertion from another origin is refused'`: helper built with `origin => 'http://evil.localhost:3001'` → `auth/complete` 400.
- [ ] **Step 2: Run it.** Expected: the first subtest fails at `register/complete` with 400 "Registration verification failed" (origin `http://localhost` ≠ `http://localhost:3001`). If it fails somewhere else instead, that is a separate server bug: stop and fix it in its own commit with its own subtest before continuing.
- [ ] **Step 3: Fix `$build_webauthn`** so `$origin` is the request's scheme, host and port (`$self->req->url->to_abs` with path, query and fragment dropped) when the tenant has no `canonical_domain`, and `https://<canonical_domain>` when it has one. `rp_id` is unchanged.
- [ ] **Step 4: Run** `t/controller/webauthn-ceremony.t t/controller/webauthn.t t/auth/webauthn*.t`. Expected: PASS.
- [ ] **Step 5: Commit** "Keep the port in the WebAuthn origin, and test a real passkey ceremony".

### Task 2: Registration in the browser, and the signup link

**Files:**
- Modify: `templates/auth/register-passkey.html.ep` (script and ABOUTME)
- Modify: `templates/tenant-signup/complete.html.ep:145`
- Test: `t/controller/register-passkey.t`, `t/playwright/passkeys.spec.js` (created here)

**Interfaces:**
- Produces: page elements `#register-passkey-btn`, `#passkey-message`; on success `#passkey-message` reads "Passkey registered." The spec file defines `async function addVirtualAuthenticator(page)` returning `{ client, authenticatorId }` (CDP `WebAuthn.enable` + `WebAuthn.addVirtualAuthenticator` with `protocol: 'ctap2', transport: 'internal', hasResidentKey: true, hasUserVerification: true, isUserVerified: true`) and reuses the magic-link helper pattern from `auth-journeys.spec.js`.

- [ ] **Step 1: Write the failing tests.**
  - `t/controller/register-passkey.t`: `subtest 'the signup page links to passkey registration'` asserts `complete.html.ep` renders an `a[href$="/auth/register-passkey"]` and none ending `/auth/passkey/register`.
  - `t/playwright/passkeys.spec.js` (`test.skip(browserName !== 'chromium')`, base URL `http://localhost:3001` because an IP is not a valid RP ID): `test('a signed-in user registers a passkey')` signs in by magic link, opens `/auth/register-passkey`, clicks the button, expects `#passkey-message` to have text "Passkey registered." and `WebAuthn.getCredentials` to return one credential.
- [ ] **Step 2: Run both.** Expected: the Perl test fails on the href; the spec fails on "Passkey registration is not yet available."
- [ ] **Step 3: Implement.** Fix the href. Replace the stub script: `b64urlToBuf(str) -> ArrayBuffer` and `bufToB64url(buf) -> string` helpers; decode `challenge`, `user.id` (sent as a UTF-8 string by the server, so encode it with `TextEncoder`, not base64url) and `excludeCredentials[].id`; call `navigator.credentials.create({ publicKey })`; POST the Interfaces shape from Task 1 to `register/complete`; show the server's `error` on failure and the `DOMException` message on a cancelled prompt.
- [ ] **Step 4: Run both.** Expected: PASS.
- [ ] **Step 5: Commit** "Register passkeys from the browser, and link signup to the page".

### Task 3: Passkey sign-in, for the site and for the MCP connector

**Files:**
- Modify: `templates/auth/login.html.ep` (section, script, ABOUTME)
- Modify: `t/playwright/auth-journeys.spec.js:84-94`
- Test: `t/playwright/passkeys.spec.js`

**Interfaces:**
- Consumes: `addVirtualAuthenticator` and the registration journey from Task 2.
- Produces: `#passkey-section` visible when `window.PublicKeyCredential` exists; `#passkey-login-btn`; messages in `#passkey-login-message`.

- [ ] **Step 1: Write the failing tests** in `passkeys.spec.js`:
  - `test('a registered passkey signs in')`: register (Task 2 journey), clear cookies, open `/auth/login`, fill `#email`, click `#passkey-login-btn`, expect the URL to leave `/auth/login` and `/` to show a signed-in page.
  - `test('passkey sign-in with no email asks for one')`: click with `#email` empty; expect `#passkey-login-message` "Enter your email address first." and no request to `/auth/webauthn/auth/begin` (`page.on('request')`).
  - `test('a cancelled prompt leaves the page usable')`: `WebAuthn.clearCredentials`, click; expect a message in `#passkey-login-message` and the magic-link button still enabled.
  - `test('a deactivated account is refused')`: after registering, make `_login_allowed` false for the user the way the existing deactivated-account tests do (`grep -rn _login_allowed t`); expect "This account is no longer active." in `#passkey-login-message`.
  - `test('the MCP connector consent is reached by passkey')`: in the `sacp` tenant (`http://sacp.localhost:3001`), with a staff user who has a passkey and a client from `Registry::DAO::OAuthClient->register` (redirect `https://claude.ai/api/mcp/auth_callback`), clear cookies, open `/oauth/authorize?<response_type=code, client_id, redirect_uri, code_challenge, code_challenge_method=S256, state=xyz>`, expect `/auth/login`, sign in by passkey, expect the consent page, approve, and expect a navigation to the callback URL whose query has `code` and `state=xyz` (intercept with `page.route` so the browser never leaves).
  - In `auth-journeys.spec.js`, rename the hidden-by-default test to `'passkey section is shown only where passkeys are supported'` and assert it is visible in Chromium.
- [ ] **Step 2: Run** `npx playwright test t/playwright/passkeys.spec.js t/playwright/auth-journeys.spec.js --project=chromium`. Expected: the new sign-in tests and the renamed test fail.
- [ ] **Step 3: Implement** the login script with the Task 2 helpers inlined: show the section when supported; on click, read `#email`, POST `{ email }` to `auth/begin`, decode `challenge` and `allowCredentials[].id`, call `navigator.credentials.get({ publicKey })`, POST the assertion shape (plus `userHandle` when present) to `auth/complete`, then `location.assign(redirect_to)`; show the server's `error` or the `DOMException` message otherwise.
- [ ] **Step 4: Run** the Step 2 command plus `--project=firefox` for `auth-journeys.spec.js`. Expected: PASS; Firefox skips `passkeys.spec.js`.
- [ ] **Step 5: Commit** "Sign in with a passkey, including to connect an MCP client".

### Task 4: Whole suite and PR

- [ ] Run `make test` and `npx playwright test`. Expected: only the known local-only failures (`t/dao/family.t`, flaky `t/job/recurring-jobs-recur.t`).
- [ ] Push `feature/passkeys-in-the-browser` and open the PR against `main` with statistics, test status and "Related Issues" (file follow-ups for discoverable-credential sign-in and a passkey management screen, and link them).
