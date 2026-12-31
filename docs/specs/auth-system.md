# Authentication System Specification

## Overview

Registry replaces password-based authentication with a passwordless system built
on **WebAuthn passkeys** (primary) and **magic links** (fallback/bootstrap). API
access uses **bearer tokens**. No passwords are stored or accepted anywhere in
the system.

Authentication credentials live in the **tenant schema**, not a global table.
Each tenant is structurally self-contained — if a tenant extracts to its own
Registry instance, it carries all user credentials with it. The `registry`
schema is simply the root tenant (Tiny Art Empires), not a privileged global
store.

## Personas and Auth Flows

### Jordan (Tenant Owner)

1. Visits `tinyartempire.com`, starts `tenant-signup` workflow
2. Completes profile, team setup (no password field), pricing, review, payment
3. Session cookie is set when the workflow begins — Jordan stays logged in
   throughout
4. On the completion page, prompted to register a passkey ("Secure your account
   with quick login")
5. Email verification is sent during the `users` step — non-blocking, but
   gates delivery of team member invitations

### Morgan (Admin/Program Manager)

1. Jordan adds Morgan during signup (team members section of `users` step)
2. Morgan's user record is created in the tenant schema with `invite_pending`
   flag
3. Once Jordan verifies their email, Morgan receives a **single-use magic link**
   (24-hour default expiry, configurable per tenant)
4. Morgan clicks the link, establishes a session, and is immediately prompted to
   register a passkey
5. Subsequent logins use passkey; magic link available as fallback

### Nancy (Parent)

1. Visits the tenant's domain to enroll her child
2. Enrollment workflow includes a "sign in or create account" step
3. If new: provides email, creates account, registers passkey
4. If returning: authenticates via passkey (or requests magic link)
5. Continues through enrollment workflow after authentication

### API Consumers

1. Authenticated user generates an API key from their dashboard
2. API requests include `Authorization: Bearer <key>` header
3. Same user identity, same role/permission checks as browser sessions

## Session Management

- **Transport**: Mojolicious signed-cookie sessions (no server-side session
  store for pre-alpha)
- **Default duration**: 4 hours of inactivity
- **"Remember me"**: 30 days
- **Session data**: `user_id`, `tenant_schema`, `remember_me` flag,
  `authenticated_at` timestamp
- **Revocation**: Not supported server-side in pre-alpha. Admin can deactivate
  user accounts, which causes the `before_dispatch` hook to reject the session
  on next request.
- **Logout**: "Sign out", in the group Account of the menu on every page of a
  signed-in person. It clears the session cookie, shows the public front page, and
  has the browser drop the pages it kept (`Clear-Site-Data: "cache"`), so Back asks
  for them again. A page that the browser kept whole asks again too
  (`public/js/sign-out.js`)

## Data Model

All tables live in the **tenant schema**. Migrations must propagate to all
existing tenant schemas (same pattern as `add-user-fields-for-family.sql`).

### `passkeys` Table

```sql
CREATE TABLE IF NOT EXISTS passkeys (
    id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
    user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    credential_id bytea NOT NULL UNIQUE,
    public_key bytea NOT NULL,
    sign_count bigint NOT NULL DEFAULT 0,
    device_name text,  -- user-friendly label, e.g. "Morgan's MacBook"
    created_at timestamptz DEFAULT now(),
    last_used_at timestamptz
);

CREATE INDEX idx_passkeys_user_id ON passkeys(user_id);
CREATE INDEX idx_passkeys_credential_id ON passkeys(credential_id);
```

### `magic_link_tokens` Table

```sql
CREATE TABLE IF NOT EXISTS magic_link_tokens (
    id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
    user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    token_hash text NOT NULL UNIQUE,  -- SHA-256 hash, never store plaintext
    purpose text NOT NULL CHECK (purpose IN ('login', 'invite', 'recovery')),
    expires_at timestamptz NOT NULL,
    consumed_at timestamptz,
    created_at timestamptz DEFAULT now(),
    code_tries integer NOT NULL DEFAULT 0  -- tries of the code in the mail
);

CREATE INDEX idx_magic_link_tokens_user_id ON magic_link_tokens(user_id);
CREATE INDEX idx_magic_link_tokens_token_hash ON magic_link_tokens(token_hash);
```

### `api_keys` Table

```sql
CREATE TABLE IF NOT EXISTS api_keys (
    id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
    user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    key_hash text NOT NULL UNIQUE,  -- SHA-256 hash, never store plaintext
    key_prefix text NOT NULL,  -- first 8 chars for identification (e.g. "rk_live_a")
    name text NOT NULL,  -- user-friendly label
    scopes bigint NOT NULL DEFAULT 0,  -- bitvector for permissions
    expires_at timestamptz,  -- NULL = no expiry
    last_used_at timestamptz,
    created_at timestamptz DEFAULT now()
);

CREATE INDEX idx_api_keys_user_id ON api_keys(user_id);
CREATE INDEX idx_api_keys_key_hash ON api_keys(key_hash);
```

### `users` Table Changes

- `passhash` column: Make nullable (`ALTER TABLE users ALTER COLUMN passhash
  DROP NOT NULL`). Leave the column in place — no data migration needed since
  new users won't have passwords. Existing `Crypt::Passphrase` code can remain
  dormant.
- Add `email_verified_at timestamptz` column to `users` table (currently email
  lives only in `user_profiles`, but verification status belongs on the identity)
- Add `invite_pending boolean DEFAULT false` column if not already present

### Tenant Configuration

The `tenants` table (or tenant config) needs:

- `canonical_domain text` — used as WebAuthn relying party ID and magic link
  URL base. Defaults to `<slug>.tinyartempire.com`. Updated when a domain alias
  is configured.
- `magic_link_expiry_hours integer DEFAULT 24` — configurable per tenant

## WebAuthn (Passkeys) Implementation

### Relying Party Configuration

- **RP ID**: Tenant's canonical domain (e.g., `dance-stars.com` or
  `dance-stars.tinyartempire.com`)
- **RP Name**: Tenant's display name from their profile
- **RP Origin**: `https://<canonical_domain>`
- When a tenant transitions from subdomain to custom domain, existing passkeys
  become invalid and users must re-register (magic link fallback handles this
  gracefully)

### Registration Flow

1. Server generates challenge, stores in session
2. Browser calls `navigator.credentials.create()` with challenge and RP config
3. Browser returns attestation response
4. Server verifies attestation, extracts credential ID and public key
5. Server stores in `passkeys` table with user-provided device name

A signed-in person gets there by "Add a passkey", in the group Account of the
menu. The passkey is named by their email address, which password managers show,
or by the username where an account has no address. Nobody is asked for a
username: it is the person's first name, several people may have the same one, and
nobody signs in with it.

### Authentication Flow

1. Server generates challenge, stores in session
2. Server sends an empty `allowCredentials`: nobody says who they are first, and
   the passkey names its person
3. Browser calls `navigator.credentials.get()` with challenge
4. Browser returns assertion response
5. Server verifies assertion signature against stored public key
6. Server verifies and updates `sign_count` (replay protection)
7. Server sets session cookie

### Discoverable Credentials

Require discoverable credentials (`residentKey: required`) so the user doesn't need to
enter their email address first. The browser's credential picker shows
available passkeys for the domain. This enables the ideal UX: visit site →
biometric prompt → logged in.

### Words on the Pages

People know Face ID and their fingerprint, not passkeys. On the web both are
reached only through a passkey, so the sign-in page has one button for all of
them: "Sign in with Face ID, fingerprint or passkey". Verification of the user is
`preferred`, not required: a security key that is only touched works too.

### The Offer after a Sign-In by Email

Whoever signs in by the button or the code of a mail, and has no passkey in this
tenant, is offered one: "Use Face ID or a fingerprint next time?", with "Set it
up" and "Not now". It stands above the first full page of the shell, and changes no
landing. The session holds `offer_passkey` from the sign-in until that page is
rendered; fragments, error pages and pages with `no_offers` (the connector's
consent) leave it for the next. An invite leads to the page for a passkey itself.

The offer is hidden in the HTML. `public/js/passkey-offer.js` shows it where the
device can verify its user. The pages of the sign-in ask the device beforehand and
keep the answer for the tab, so the offer is there before the page is painted; only
when there is no answer yet does it appear a moment later. "Not now" is remembered
in the browser for a year, as a time and nothing else.

## Magic Links Implementation

### Token Generation

1. Generate 32 bytes of cryptographic randomness (`Crypt::URandom`)
2. Base64url-encode for the URL token
3. SHA-256 hash for storage in `magic_link_tokens.token_hash`
4. The plaintext token appears only in the email link, never stored

### Link Format

```
https://<tenant_domain>/auth/magic/<base64url_token>
```

### Verification Flow

1. User clicks link
2. Server extracts token from URL, computes SHA-256 hash
3. Looks up `magic_link_tokens` by `token_hash` in the tenant schema
4. Validates: not expired, not consumed
5. Shows a page with one button, and changes nothing: mail scanners open links
   too
6. **Sign In** on that page (POST) marks the token consumed
   (`consumed_at = now()`) and signs in the device that opened the link
7. Redirects to appropriate destination (invite → passkey registration,
   login → dashboard, etc.)

### The Code in the Mail

The same mail carries a 6-digit code, for the device that asked. The page shown
after asking has a box for it (`POST /auth/magic/code`), which works without
JavaScript and takes spaces and dashes. The mail asks to give the code to nobody,
and its subject does not hold it: a lock screen shows the subject.

- **Which request**: the session holds the hash of the token in the last mail that
  was sent to this browser for the address it asked for last, so a code works only
  in the browser that asked. A request that sends no mail leaves it as it was: the
  code of the mail before goes on working. An address that never got a mail here,
  because it has no account, a closed one, or one that has had its mails for the
  hour, gives a random hash instead. The hash is encrypted under the application's
  secret, anew for each request: the session cookie itself is signed, not
  encrypted, and anybody can read their own. It would otherwise show whether a mail
  went. Asking for another address always ends the request before it, or one's own
  code would tell, by still working, that the other address has no account.
- **Which code**: an HMAC of the token's hash under the application's secret. No
  row holds it; the mail is given it on the way out.
- **Five tries**: `magic_link_tokens.code_tries` is raised by one conditional
  UPDATE before the code is looked at, so tries that come together, or to several
  processes, are never more than five. The link in the mail still works after
  them. What is not 6 digits is not counted.
- **Ten wrong codes a day**: the same UPDATE looks at the sum of `code_tries` over
  all mails of the account in this tenant, with the account's row locked. After ten,
  no code is taken for the account, the right one included, until 24 hours after the
  mails with the wrong tries ended. When each try was made is not stored, so this can
  be longer than a day by as long as a link lasts. Links and passkeys go on working.
  A right code takes its own try back when it signs in, and leaves the wrong ones
  counted; so does a sign-in by the link.
- **Once**: the code and the link spend the same `consumed_at`. Both end at
  `expires_at`, and both ask whether the account is active and has a role here.
- **One answer**: a wrong code, a spent one, one after too many wrong ones and an
  address with no account get the same page, which says that the button in the mail
  works too. Only the right code is told that an account is closed. What remains
  is time: an address with an account is answered later, because a mail is sent.

The forms that ask for a mail, take the code and confirm a link are sent once,
however often the button is pressed (`public/js/send-once.js`): the browser drops the
answer to a first press when a second follows, and with it the session. Without
JavaScript a second press can still lose the sign-in. The server does not answer the
repeat with a session, because the code would then work twice.

A mail made by the account step of a booking (`AccountCheck`) has no code, and
the page after it no box: no browser asked for that mail on the sign-in page.

`verified_at` is no longer used. It held the approval of an earlier design.

### Rate Limiting

- Sign-in mails: 5 an hour for one account (`MagicLinkToken->generate_for_mail`).
  Beyond that the page says the same, and no mail goes
- Wrong codes: ten a day for one account, see above
- `/auth/magic/request` and `/auth/magic/code`: the sign-in limit, 10 requests a
  minute for one IP address

## API Key Implementation

### Key Generation

1. Generate 32 bytes of cryptographic randomness
2. Format: `rk_<environment>_<base64url_random>` (e.g., `rk_live_a1b2c3...`)
3. Store SHA-256 hash in `api_keys.key_hash`
4. Store first 8 characters in `api_keys.key_prefix` for identification
5. **Display the full key exactly once** at creation time — it cannot be
   retrieved after

### Authentication Flow

1. Extract token from `Authorization: Bearer <token>` header
2. Compute SHA-256 hash
3. Look up `api_keys` by `key_hash` in the tenant schema (tenant determined
   from subdomain/header as usual)
4. Validate: not expired
5. Update `last_used_at`
6. Load associated user, populate `current_user` in stash

### Scopes (Bitvector)

```
Bit 0 (1):   read        - Read access to tenant data
Bit 1 (2):   write       - Create/update records
Bit 2 (4):   delete      - Delete records
Bit 3 (8):   admin       - Administrative operations
Bit 4 (16):  enrollment  - Enrollment management
Bit 5 (32):  financial   - Payment and financial data
Bit 6 (64):  reporting   - Reports and analytics
Bit 7 (128): webhooks    - Webhook management
```

Scope definitions will expand as the API surface grows. A scope of `0` means
no restrictions (full access — backward compatible default for admin-generated
keys). Scope checks use bitwise AND: `($key->scopes & $required_scope) ==
$required_scope`.

## Changes to Existing Code

### `lib/Registry.pm`

**`before_dispatch` hook** (lines 172–195): Extend to support three auth
methods in priority order:

1. **Bearer token**: Check `Authorization` header → look up API key in tenant
   schema → populate `current_user`
2. **Session cookie**: Existing logic, but look up user in **tenant schema**
   (not the global `registry` DAO) based on `tenant_schema` stored in session
3. **No auth**: Continue as unauthenticated

The tenant must be resolved **before** auth, since credentials live in the
tenant schema. Current tenant resolution (subdomain/header/cookie) already
runs first — this ordering is correct.

**`require_auth` helper** (lines 200–219): Change the unauthenticated redirect
from `/user-creation` to `/auth/login`.

**Session writing**: Add `$c->session(user_id => $user->id, tenant_schema =>
$tenant)` at each authentication success point (passkey verification, magic
link consumption, and during signup workflow).

### `lib/Registry/DAO/WorkflowSteps/RegisterTenant.pm`

- Remove password handling from user creation
- Remove `_generate_temp_password()` method
- Create users without `passhash`
- For team members: create `magic_link_tokens` record with purpose `invite`
  instead of generating temp passwords
- Queue invitation email delivery (gated on Jordan's email verification)

### `templates/tenant-signup/users.html.ep`

- Remove the `admin_password` field (lines 37–41)
- Remove `required` from the removed field
- Add brief explanation: "You'll set up secure login after signup"

### `templates/tenant-signup/complete.html.ep`

- Add passkey registration prompt with WebAuthn JavaScript
- Include "Skip for now" option (user can register passkey later via magic
  link on return)

### `lib/Registry/DAO/User.pm`

- `passhash` becomes optional in `create` — don't require `password` param
- Keep `Crypt::Passphrase` code in place but dormant (no active callers)
- Add methods: `passkeys`, `magic_link_tokens`, `api_keys` (relationship
  accessors)

## New Code

### Routes

```
GET  /auth/login                  → Login page (passkey prompt + magic link request)
POST /auth/magic/request          → Send the mail with the link and the code
POST /auth/magic/code             → Sign in the device that asked, by the code in the mail
GET  /auth/magic/:token           → Page with the button to sign in here (changes nothing)
POST /auth/magic/:token/complete  → Sign in the device that opened the link
POST /auth/webauthn/register/begin   → Start passkey registration (returns challenge)
POST /auth/webauthn/register/complete → Complete passkey registration
POST /auth/webauthn/auth/begin       → Start passkey authentication (returns challenge)
POST /auth/webauthn/auth/complete    → Complete passkey authentication
POST /auth/logout                 → Clear session
GET  /auth/verify-email/:token    → Verify email address
```

All `/auth/*` routes are unprotected (no `require_auth`).

### New DAO Classes (Object::Pad feature classes)

All new classes use the project's standard Object::Pad pattern:

```perl
use 5.34.0;
use experimental 'signatures';
use Object::Pad;

class Registry::DAO::Passkey :isa(Registry::DAO::Base) { ... }
```

- `Registry::DAO::Passkey` — CRUD for passkeys table, sign count tracking
- `Registry::DAO::MagicLinkToken` — create, find_by_hash, consume, expired?
- `Registry::DAO::ApiKey` — create (returns plaintext once), find_by_hash,
  check_scope (bitvector AND)

### WebAuthn Library (`Registry::Auth::WebAuthn`)

Custom implementation built from spec using low-level crypto primitives. No
dependency on `Authen::WebAuthn` — that module lacks discoverable credential
support, has incomplete validation, and depends on Mouse. Our implementation
uses Object::Pad feature classes throughout.

```perl
class Registry::Auth::WebAuthn {
    field $rp_id :param :reader;
    field $rp_name :param :reader;
    field $origin :param :reader;

    # Registration
    method generate_registration_options($user_id, $user_name, $user_display_name, %opts);
    method verify_registration_response($challenge, $client_data_json, $attestation_object);

    # Authentication (supports discoverable credentials)
    method generate_authentication_options(%opts);  # allow_credentials optional
    method verify_authentication_response($challenge, $client_data_json,
        $authenticator_data, $signature, $credential_public_key, $stored_sign_count);
}
```

Supporting classes:

- `Registry::Auth::WebAuthn::Challenge` — challenge generation and
  session storage
- `Registry::Auth::WebAuthn::COSE` — COSE key parsing (decode CBOR
  public keys to `Crypt::PK::ECC` / `Crypt::PK::RSA` objects)
- `Registry::Auth::WebAuthn::AuthenticatorData` — parse the 37+ byte
  authenticator data structure (rpIdHash, flags, signCount, attested
  credential data)

The implementation covers WebAuthn Level 2 for three algorithms:

- **ES256** — P-256 ECDSA (most common, used by platform authenticators)
- **RS256** — RSA with SHA-256 (legacy compatibility)
- **EdDSA** — Ed25519 (modern authenticators, via `Crypt::PK::Ed25519`)

### New Controller (Object::Pad feature class)

- `Registry::Controller::Auth` — handles all `/auth/*` routes

### New Workflow Step

- `Registry::DAO::WorkflowSteps::AccountCheck` — already exists but needs
  rework: replace password verification with "sign in via passkey or request
  magic link" for enrollment workflow integration

### Frontend JavaScript

- WebAuthn registration and authentication calls
  (`navigator.credentials.create/get`)
- No external JS dependencies required — WebAuthn is a browser-native API
- Progressive enhancement: detect `window.PublicKeyCredential` support,
  fall back to magic-link-only if absent

### CPAN Dependencies

New dependencies (added to `cpanfile`):

- `CBOR::XS` — CBOR decoding for WebAuthn attestation objects and COSE keys
- `CryptX` — provides `Crypt::PK::ECC` (ES256 signature verification),
  `Crypt::PK::RSA` (RS256), and `Crypt::Digest::SHA256`
- `Crypt::URandom` — cryptographic random bytes for challenges and tokens
- `MIME::Base64` (core) — base64url encoding for WebAuthn and tokens
- `Digest::SHA` (core) — SHA-256 hashing for token storage

Not needed (removed from earlier draft):

- ~~`Authen::WebAuthn`~~ — replaced by `Registry::Auth::WebAuthn` (custom,
  Object::Pad, fewer deps, full discoverable credential support)
- ~~`Crypt::OpenSSL::X509`~~ — not needed without attestation verification
- ~~`Net::SSLeay`~~ — already a Mojolicious transitive dep, not directly used
- ~~`Mouse`~~ — avoided entirely by using Object::Pad

## Email Verification Flow

1. During signup `users` step, when Jordan provides their email:
   - Generate verification token (same mechanism as magic links, purpose
     `verify_email` — or reuse magic_link_tokens with a `verification` purpose)
   - Send verification email with link
2. Verification link: `https://<tenant_domain>/auth/verify-email/<token>`
3. On click: mark `users.email_verified_at = now()`
4. Check: before sending team member invitation magic links, verify
   `inviter.email_verified_at IS NOT NULL`
5. Post-signup, show persistent banner if email unverified:
   "Verify your email to activate team invitations"

## Error Handling

### Passkey Errors

| Scenario | User-Facing Behavior |
|----------|---------------------|
| Browser doesn't support WebAuthn | Hide passkey option, show magic link only |
| No passkey was used, or the prompt was cancelled | "No passkey was used. If this device has none for this site, sign in by email, then add one." |
| Credential not found in DB, or any other failure | "Signing in with a passkey did not work. Try again, or sign in by email." Never the browser's own words |
| Sign count regression (replay) | Reject auth, flag credential, prompt magic link |
| Registration is cancelled | "No passkey was added. Try again when you are ready." |
| Registration fails | "The passkey was not added, because something went wrong. Try again later." |

### Magic Link Errors

| Scenario | User-Facing Behavior |
|----------|---------------------|
| Token expired | "This link has expired. Request a new one." with request form |
| Token already used | "This link has already been used. Request a new one." |
| Token not found | Generic "Invalid link" (don't leak whether token existed) |
| Email not found in tenant, or its account had its mails for the hour | The same page as any other: "If an account exists for that email address, …" (don't leak) |
| Code wrong, spent or too old, too many wrong ones, or no account | "That code did not work." and what to do, the same for all |

### API Key Errors

| Scenario | HTTP Response |
|----------|--------------|
| Missing/malformed Authorization header | 401 `{"error": "Authentication required"}` |
| Invalid key | 401 `{"error": "Invalid API key"}` |
| Expired key | 401 `{"error": "API key expired"}` |
| Insufficient scope | 403 `{"error": "Insufficient permissions"}` |

### General

- All auth failure responses must be constant-time (prevent timing attacks on
  token/key lookups)
- Never reveal whether an email exists in error messages to unauthenticated
  users
- Log all auth events (success and failure) with IP, user agent, timestamp,
  and tenant

## Account Recovery

For pre-alpha, recovery is:

1. **Primary**: User requests a magic link to their registered email
2. **Last resort**: Contact tenant admin, who can reset credentials from admin
   dashboard (deactivate old passkeys, generate new magic link)
3. **Future**: Backup codes, recovery email — out of scope for this spec

Admin credential reset requires:

- Admin dashboard UI to list a user's passkeys and deactivate them
- Admin action to generate a magic link on behalf of a user
- Audit log entry for all admin credential actions

## Domain Alias Considerations

- Tenant's `canonical_domain` is used as WebAuthn RP ID
- When a tenant configures a domain alias (`dance-stars.com`), update
  `canonical_domain`
- Existing passkeys registered under the old domain become invalid
- Users will be prompted to re-register passkeys via magic link fallback
- Magic links use the `canonical_domain` for URL generation, so they work
  immediately after domain change
- Consider: during domain transition, briefly accept passkeys from **both**
  domains? This adds complexity and may not be worth it for pre-alpha.

## Testing Plan

### Unit Tests (`t/dao/`)

- `t/dao/passkey.t` — CRUD operations, sign count updates, cascade delete
- `t/dao/magic-link-token.t` — creation, hash verification, consumption,
  expiry, single-use enforcement
- `t/dao/api-key.t` — creation, hash verification, scope bitvector checks,
  expiry, prefix storage
- `t/dao/user-auth.t` — user creation without password, relationship accessors

### Controller Tests (`t/controller/`)

- `t/controller/auth.t` — all `/auth/*` routes:
  - Magic link request (valid email, unknown email, rate limiting)
  - Magic link consumption (valid, expired, already used, invalid)
  - WebAuthn registration begin/complete (mock challenge/response)
  - WebAuthn authentication begin/complete
  - Logout
  - Email verification
- `t/controller/api-auth.t` — bearer token authentication:
  - Valid key, invalid key, expired key, scope enforcement
  - Interaction with `require_auth` and `require_role`

### Integration Tests (`t/integration/`)

- `t/integration/auth-flow.t` — full magic link flow: request → email (check
  outbox/log) → consume → session established → protected route accessible
- `t/integration/tenant-signup-auth.t` — signup workflow creates session,
  completion step offers passkey registration, team member tokens created
- `t/integration/multi-tenant-auth.t` — credentials in one tenant don't
  grant access to another tenant

### Security Tests (`t/security/`)

- `t/security/auth-security.t`:
  - Timing-safe token comparison
  - Rate limiting on magic link requests
  - Rate limiting on failed token lookups
  - Session fixation prevention
  - CSRF protection on all auth POST routes
  - Token entropy validation (sufficient randomness)
  - Cross-tenant credential isolation

### Playwright Tests (`t/playwright/`)

These are the journey tests that motivated this spec:

- `t/playwright/journey-onboarding.spec.js` — Jordan signs up → registers
  passkey → Morgan receives invite → Morgan registers passkey → Morgan
  creates program/session → Nancy enrolls → Nancy registers passkey
- `t/playwright/auth-passkey.spec.js` — passkey registration and
  authentication UX, browser compatibility, fallback behavior
- `t/playwright/auth-magic-link.spec.js` — magic link request UX, error
  states, expired link handling
- `t/playwright/auth-session.spec.js` — session expiry, remember me,
  logout, re-auth UX

## Implementation Order

1. **Database migrations** — `passkeys`, `magic_link_tokens`, `api_keys`
   tables; `users.passhash` nullable; `users.email_verified_at` column;
   tenant `canonical_domain`
2. **DAO classes** — `Passkey`, `MagicLinkToken`, `ApiKey` with full test
   coverage (Object::Pad feature classes, `:isa(Registry::DAO::Base)`)
3. **WebAuthn library** — `Registry::Auth::WebAuthn` and supporting classes
   (`Challenge`, `COSE`, `AuthenticatorData`). Object::Pad feature classes.
   Built on `CBOR::XS` + `CryptX`. Full unit test coverage against known
   WebAuthn test vectors before integration.
4. **Magic links** — token generation, email sending (via existing
   `Registry::DAO::Notification`), consumption, controller routes. Add new
   templates to `Registry::Email::Template`. This unblocks all auth flows
   since magic links bootstrap first sessions.
5. **Session management** — `before_dispatch` rewrite, session writing,
   `require_auth` redirect update, logout
6. **WebAuthn controller integration** — registration and authentication
   flows, frontend JS, `/auth/webauthn/*` routes
7. **Signup workflow changes** — remove password field, add passkey
   registration to completion page, email verification, invitation token
   generation
8. **API keys** — generation, bearer token auth in `before_dispatch`, scope
   checking, admin dashboard UI
9. **Enrollment workflow auth** — "sign in or create account" step with
   passkey/magic link integration
10. **Playwright journey tests** — full onboarding journey with all three
    personas (Jordan → Morgan → Nancy)

## Resolved Decisions

1. **Email delivery**: Already implemented. `Registry::DAO::Notification` +
   `Email::Sender::Simple` handles delivery. `Registry::Email::Template`
   handles rendering. Just need new templates for auth emails.
2. **Passkey attestation**: Accept `none`. No hardware attestation required.
   Consumer-facing app; attestation reduces compatibility for no meaningful
   security gain.
3. **Multiple passkeys per user**: Yes. Users can register multiple passkeys
   (phone + laptop + security key). The `passkeys` table supports multiple
   rows per `user_id`.
4. **API key management**: Any authenticated user can generate keys. Keys
   cannot exceed the user's own role permissions — scope bitvector is
   intersected with the user's role capabilities at validation time.
5. **WebAuthn library**: Custom implementation (`Registry::Auth::WebAuthn`)
   using Object::Pad feature classes, built on `CBOR::XS` + `CryptX`. Avoids
   `Authen::WebAuthn` due to: missing discoverable credential support,
   incomplete spec validation, Mouse dependency, bus-factor-1 maintenance.

### Email Infrastructure (Existing)

Email delivery already exists in the codebase:

- `Email::Simple` and `Email::Sender::Simple` in cpanfile
- `Registry::DAO::Notification` — `send_email` method handles delivery
- `Registry::Email::Template` — HTML/text email renderer with inline CSS

New email templates needed (added to `Registry::Email::Template`):

- `magic_link_login` — "Click to sign in" with link and expiry notice
- `magic_link_invite` — "You've been invited to [tenant]" with link, role,
  and expiry notice
- `email_verification` — "Verify your email address" with link
- `passkey_registered` — confirmation that a new passkey was added (security
  notification)
- `passkey_removed` — confirmation that a passkey was deactivated (security
  notification)

## Resolved Decisions (continued)

6. **Domain alias mechanics**: Resolved in separate spec
   (`docs/specs/custom-domains.md`). CNAME-based, self-service, 1 domain per
   tenant, managed via Render API.
7. **EdDSA support**: Included in initial implementation. The WebAuthn library
   (`Registry::Auth::WebAuthn`) supports ES256 (P-256 ECDSA), RS256, and
   EdDSA (Ed25519) from day one. `CryptX` provides `Crypt::PK::Ed25519` for
   signature verification. Test vectors for all three algorithms required.
