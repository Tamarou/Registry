# Passkeys in the browser

Approved by perigrin, 2026-12-12.

## Intent

The WebAuthn endpoints and their crypto exist, but the browser half was never built:
the registration page's button says "Passkey registration is not yet available", the
login page's passkey section is hidden with nothing behind it, and the signup-complete
page links to a route that does not exist. Today every sign-in is a magic link, so it
rests entirely on email. Passkeys should work for tenants, staff and families, and for
signing in to the MCP connector, which reaches the same login page through
`/oauth/authorize`.

## Goals

- A signed-in user can register a passkey at `/auth/register-passkey`.
- A user with a passkey can sign in with it from `/auth/login`, using the email typed
  into the magic-link form, and lands where `_landing` sends them (the stored
  `return_to`, which for the MCP connector is the OAuth consent screen).
- The signup-complete page links to `/auth/register-passkey`.
- The first test that runs a real registration and a real sign-in end to end.

## Non-goals

- Signing in without typing an email (discoverable credentials / autofill UI). The
  server's `auth/begin` needs the email.
- A screen to list or remove passkeys.
- Any change to how `/mcp` calls authenticate: they keep using OAuth bearer tokens.

## Approaches

1. **Inline scripts in the two templates, against the existing endpoints** (chosen).
   The templates already carry their own small scripts; the server's options and
   response shapes are fixed, so the browser only converts base64url to and from
   buffers around `navigator.credentials.create` and `.get`.
2. A shared JS file in `public/`. Two callers do not justify it yet.
3. A WebAuthn client library from a CDN. Adds a dependency and a third-party script
   on the sign-in page for about forty lines of conversion.

## Design

- `templates/auth/register-passkey.html.ep`: the button calls
  `POST /auth/webauthn/register/begin`, decodes `challenge`, `user.id` and each
  `excludeCredentials[].id`, calls `navigator.credentials.create`, and posts `id`,
  `rawId`, `type` and `response.{clientDataJSON,attestationObject}` (base64url) to
  `POST /auth/webauthn/register/complete`. It shows success, or the server's error.
- `templates/auth/login.html.ep`: the passkey section is shown only when
  `window.PublicKeyCredential` exists. Its button takes the email field's value (asks
  for one if empty), calls `POST /auth/webauthn/auth/begin`, decodes `challenge` and
  `allowCredentials[].id`, calls `navigator.credentials.get`, posts `id`, `rawId`,
  `type` and `response.{clientDataJSON,authenticatorData,signature,userHandle}` to
  `POST /auth/webauthn/auth/complete`, and follows `redirect_to`.
- `templates/tenant-signup/complete.html.ep:145`: `/auth/passkey/register` becomes
  `/auth/register-passkey`.
- `t/playwright/passkeys.spec.js`, Chromium only (Firefox has no virtual
  authenticator), using a CDP virtual authenticator:
  1. sign in by magic link, register a passkey, sign out, sign in with the passkey;
  2. open `/oauth/authorize` for a registered client while signed out, sign in with
     the passkey, reach the consent screen, approve, and see a redirect carrying a
     `code`.
- Any server bug the real ceremony exposes is fixed in its own commit with a Perl
  test that reproduces it.

## Constraints

- `/auth/webauthn/*` is exempt from the CSRF token check (`lib/Registry.pm:1025`);
  the scripts send JSON with `Content-Type: application/json`.
- `ReturnTo::safe` drops a `return_to` longer than 2048 characters; an over-long
  authorize URL would land on the dashboard instead of the consent screen. This
  affects magic links equally and is out of scope.
- A passkey is bound to the hostname it was registered on; a tenant moving to a
  custom domain re-registers (already warned in `TenantDomains`).

## Left to the builder

Copy and layout of status messages, following the existing templates.
