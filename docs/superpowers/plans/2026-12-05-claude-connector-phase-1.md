# Claude Connector, Phase 1 (Read-Only) Implementation Plan

> **Approved by perigrin, 2026-12-07,** with the rulings in "Decided with perigrin (2026-12-07)" at the end; every task below agrees with them. Refreshed against `main` at 3327aaf (written against edbdcd6). Execution is subagent-driven through a git-zhi chain, one PR per plan PR (the PR steps table below).

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A studio owner adds her tenant's canonical host plus `/mcp` to claude.ai as a custom connector, signs in with her magic link, approves the connection, and Claude reads her programs, capacity, waitlists, schedule and (when she may see money) revenue, owed and possible money from Registry's own data, as her, in her tenant only.

**Architecture:** Each tenant host serves an OAuth 2.1 authorization server (RFC 8414 and RFC 9728 metadata, RFC 7591 registration, authorization code with S256 PKCE, rotating refresh tokens, RFC 7009 revocation), with clients, codes and tokens stored hashed in the tenant's own schema. `POST /mcp` is CPAN `MCP` 0.15 in stateless HTTP mode. The OAuth access token is resolved once, in the existing `before_dispatch` bearer path, and the SDK's `auth` callback admits only a request that path authenticated. Tools live in `lib/Registry/MCP/`, hold no SQL, and call `DAO::AdminDashboard`, `DAO::Event` and friends on `$c->dao` (the host's tenant schema), so the connector and the `/admin` dashboard share one query path.

**Tech Stack:** Perl 5.42, Object::Pad, Mojolicious (>= 9.41, which MCP 0.15 requires), Mojo::Pg, PostgreSQL, Sqitch, CPAN `MCP` 0.15 (with `JSON::Schema::Tiny`, `IPC::Run`, CryptX 0.087), Crypt::URandom, Digest::SHA, carton, Test::Mojo.

**Spec:** `docs/superpowers/specs/2026-11-25-claude-connector-design.md` (approved by perigrin, 2026-12-05). Phase 2 (writes) is out of scope; this plan only leaves room for it (scopes are a list, the consent grants per role, the tool registry filters per person). Executors read the spec and this plan.

## Global Constraints

- Perl 5.42: `use 5.42.0; use utf8; use Object::Pad;` feature classes, as `lib/Registry/DAO/ApiKey.pm` and `lib/Registry/Controller/Auth.pm` are written. Every new file starts with two `ABOUTME:` lines (`#`, `--` or `%#` as the file type takes).
- No SQL outside `lib/Registry/DAO/`. Controllers, `lib/Registry.pm` and the MCP tool layer (`lib/Registry/MCP/`) call DAOs. `t/unit/no-sql-outside-dao.t`'s allowlist only shrinks; nothing in this plan adds an entry.
- Test-only code lives in `t/lib/Test/Registry/`. No mocks: tests drive the real routes, DAOs and `MCP::Server`. Never add test infrastructure to production classes.
- 100% pass rate with silent test output: no warnings, no `skip`/`TODO`. Each PR runs `make test` and CI green before review. New test files go in directories `make test` already sweeps (`t/unit t/dao t/database t/controller t/security t/e2e`), so the Makefile does not change.
- Schema changes are Sqitch changes (`sql/deploy`, `sql/revert`, `sql/verify`, a line in `sql/sqitch.plan`) that change `registry` and loop over every tenant schema with `format('%I', ...)`, as `sql/deploy/passwordless-auth.sql:73-139` does. New changes go at the end of `sql/sqitch.plan`, after `metering-subscription-replaceable` (the last change at 3327aaf), each requiring the one before it. The same commit appends the change to `@CHANGES` in `t/database/revert-round-trip.t` (in plan order, as its header says) and adds one more reserved-word slug to `@SLUGS` (both lists hold 58 today, and the test dies when changes outnumber slugs), runs `make test-schema` and commits `sql/test-schema.sql`.
- Templates use only design-system classes and CSS custom properties (`docs/design-system.md`); no utility classes, no inline `style`.
- "Stripe is the source of truth for billing info." Owed money is read from the `payments` rows that mirror Stripe's schedule; nothing in this plan calls Stripe.
- Pre-alpha: no backward-compatibility shims.
- Money is integer cents, always a list of `{ currency, cents }`, never summed across currencies. Dates bucket by each row's own location zone; no tenant-wide zone.
- Token values, codes and tool arguments never reach a log line.
- Commit messages end with the attribution trailer the executing session is given.
- The spec's anti-goals, verbatim. Any of these makes the feature a failure, even if it works:
  - **A token reaches beyond its tenant or its person.** If a token issued at tenant A works at tenant B, or acts with more authority than the person's role, that is a security incident.
  - **Claude changes a tenant without explicit confirmation from the person,** or a change bypasses the validation the admin screens apply.
  - **A second identity system.** Studio users must not need an account anywhere but in their own tenant.
  - **Children's personal data reaches the model when the question did not need it.** In phase 1 this is a firm line (see Data minimization).
  - **Revenue numbers that disagree with the admin dashboard** for the same period. One query path, one answer.

## Review Focus

1. **claude.ai retries a refresh after a dropped response**, so the same refresh token arrives twice. perigrin's ruling 6 (call 22): within 30 seconds of the first exchange the retry gets a working pair and the studio stays connected; at 30 seconds or later it is a reuse that revokes the whole grant, as the spec says. The grace must not let one old token mint more than one live chain: each retry retires the pair the last exchange minted, so at most one pair from that token is ever live, and none is minted after 30 seconds. Pinned in Task 3 (`a rotated refresh token presented again within 30 seconds returns a new pair and retires the pair it first bought`, `reusing a rotated refresh token revokes the whole grant`) and Task 9 (`two concurrent refreshes: both are answered and exactly one pair is live`).
2. **A studio adds a custom domain after connecting.** Her token was issued at the subdomain and must keep working at both hosts, while `/mcp` is never redirected; the same token at another tenant's host, or at an unknown host that falls back to `registry`, is refused. Pinned in Task 11 (`a token works on every host of its tenant and on no other`).
3. **The person who approves is acting as another tenant** through the `as-tenant` cookie or `X-As-Tenant` (Alex holds the operator right, which lets him act as any tenant, `_acting_tenant_for`, `lib/Registry.pm:1415-1444`). Consent, codes and tokens must bind to the host's tenant, never the acted-as one. Pinned in Tasks 6 and 8 (`as-tenant cookie cannot move consent to another tenant`).
4. **A refund or payment near midnight at month end**, in a zone behind UTC: `revenue_summary` must put it in the same local month the dashboard does. Pinned in Task 12 (`a payment at 23:30 local on the last day buckets in that month, as the dashboard does`).
5. **A hostile registration**: a `client_name` holding markup or 10,000 characters, a `redirect_uri` with a fragment, userinfo or a look-alike host. Registration refuses what it cannot store safely, the consent screen escapes and labels the name, and the token request matches the URI exactly. Pinned in Tasks 6 and 8.

---

## Planner's calls (the spec's open points, decided)

1. **Token format.** Opaque, 32 random bytes from `Crypt::URandom`, base64url, with a kind prefix: `roa_` access token, `ror_` refresh token, `roc_` authorization code. Only `sha256_hex` of the whole string is stored, as `ApiKey` does (`lib/Registry/DAO/ApiKey.pm:29-50`). API keys keep `rk_`.
2. **Lifetimes.** Code 60 seconds. Access token 3600 seconds. Refresh token 30 days from its own issue; each rotation issues a fresh 30-day one. No absolute grant cap in phase 1. Unused clients (no code and no token) older than 24 hours are pruned at each registration, in the same transaction: no job.
3. **Telling OAuth tokens from API keys.** The bearer path at `lib/Registry.pm:498-542` dispatches on the prefix: `^ro[acr]_` goes to `OAuthToken->authenticate`, anything else to `ApiKey` as today. An OAuth token authenticates only `POST /mcp`; at any other path it is refused 401. On `/mcp` a token that fails leaves the request anonymous instead of rendering, so the SDK answers the 401 with `resource_metadata`. `OAuthToken->authenticate` is the one place a token is judged; the SDK `auth` callback only admits a request that path stashed as OAuth-authenticated.
4. **Grant identity.** A grant is named by the id of the authorization-code row it came from. Every token carries that `grant_id`. Reusing a code, reusing a rotated refresh token outside its grace (call 22), revoking any token, or revoking on `/admin/connections` revokes every token with that `grant_id`.
5. **Public clients only.** Registration always answers `token_endpoint_auth_method: "none"` (RFC 7591 lets the server replace the requested value). The token and revoke endpoints authenticate the client by `client_id` alone, as the spec's table says, with PKCE proving possession. No client secrets are stored. Not ruled on; kept (see the end).
6. **Redirect URIs.** `https` URLs, plus `http://localhost:<port>` and `http://127.0.0.1:<port>` loopback URIs (RFC 8252, any port) so Claude Code can connect (Task 19). Loopback URIs are accepted in every mode, production included (perigrin, ruling 4). No fragment, no userinfo. Matched exactly, as strings, as the spec says (perigrin, 2026-12-07): no port wildcard for loopback. Task 19 confirms Claude Code registers the port it actually listens on; if it does not, the executor stops and asks.
7. **Canonical host and origin.** Canonical host is `tenants.canonical_domain` when set (a verified custom domain sets it: `lib/Registry/DAO/TenantDomain.pm:51-87`), else `<slug>.<primary_base_domain>` (`lib/Registry/Utility/BaseDomain.pm:19-30`). The origin is `https` in production mode, otherwise the request's scheme, plus the request's `Host` port if it has one. Tests set `REGISTRY_BASE_DOMAINS=localhost` so `<slug>.localhost` is canonical.
   *Amended (executor, Task 6 review): RFC 8414 3.3 and RFC 9728 3.3 need the issuer and resource to be the URL the document was fetched from, so `connector_origin` is the request's own scheme (https in production), host and port and never substitutes `canonical_domain`; tokens bind to the tenant, not the host.*
8. **Resource indicator.** The resource is `<canonical origin>/mcp`. `resource` on authorize and token requests is optional; when present it must equal that string. Tokens record it and the tenant id.
9. **Return-to.** `GET /auth/login?return_to=...` stores the validated value in the session under `return_to`. `complete_magic_link` and `magic_link_complete_by_hash` redirect to it, and `webauthn_auth_complete` adds `redirect_to` to its JSON, so return-after-sign-in keeps working for passkeys once they can sign in. Making passkey sign-in work in the browser (the hidden passkey section, `templates/auth/login.html.ep:19-23`) is a separate change, not this plan (perigrin, ruling 2). Each validates it again on use and deletes it. Invite links still go to `/auth/register-passkey`. `require_auth` is not changed (the spec makes that optional).
10. **No pending-authorization state.** The consent form carries the authorize parameters as hidden fields; the POST validates them again exactly as the GET did.
11. **The tool layer.** `lib/Registry/MCP.pm` builds one `MCP::Server` per process. It builds a fresh `MCP::Server::Transport::HTTP` per request (public constructor) so `metadata_url` names that tenant's document. `lib/Registry/MCP/Tools.pm` registers the tools. A tool runs as the person, in the tenant's schema, by reading `$tool->context->controller`: `$c->stash('current_user')` (stashed by the bearer path, role read live) and `$c->dao` (the host's schema; `X-As-Tenant` is ignored on connector paths). Every tool declares `scopes => ['registry:read']`, so the SDK marks every result `cacheScope: private`, and `annotations => { readOnlyHint => true }`. Tools return `structured_result`; refusals return `text_result($sentence, 1)`; exceptions become the SDK's `Internal error` and are logged, never shown.
12. **Money gating.** `Registry::DAO::Tenant->can_see_finances($db, $slug, $user_id)` is the one seam: admin yes; staff only with `finances`; anyone else no. The money tools (`revenue_summary`, `booked_revenue`, `outstanding_instalments`) are removed from the list by the server's `tools` event, so calling one is "not found". Shared tools drop their money fields: `monthly_revenue` from `tenant_overview`, `revenue` from `list_programs`, and prices and potentials from `capacity_and_pricing`. The screens agree (perigrin, ruling 5): without finances the dashboard has no monthly revenue, no outstanding-instalments panel, no per-program or per-session revenue in the program overview, and no `paid_cents` in the enrolment export (Task 5). `program_overview`'s money is dropped in one place, `AdminDashboard->program_overview(..., finances => 0)`, which both the screen and `list_programs` call. perigrin 2026-12-08: get_program offer prices are dropped without finances.
13. **Where `finances` lives.** A `finances boolean NOT NULL DEFAULT false` column on `users` in `registry` and every tenant schema, not on `registry.tenant_users` (perigrin, ruling 1). Every person the People screen lists has a row there (`lib/Registry/Controller/People.pm:26-27`; members are copied in by `copy_user`, `lib/Registry/DAO/Tenant.pm:1336-1349`).
14. **One revenue path.** `AdminDashboard->revenue_by_period` generalises the `$MONEY` ledger (`lib/Registry/DAO/AdminDashboard.pm:41-60`) by period. `monthly_revenue` becomes a per-currency sum of `net` over `revenue_by_period(period => 'month', current => 1)`, so the dashboard's month comes out of the same code. Collected is the positive movements, refunded the negative ones (refunds and lost disputes, in the period Stripe reported them), net their sum.
15. **Owed money is one query.** `AdminDashboard->owed_instalment_totals` aggregates the rows `outstanding_instalments` reads (`payments` with `instalment_seq`, status `pending` or `failed`), with past due defined as it is there (`AdminDashboard.pm:236`). `outstanding_instalments` (the tool) groups it by due month; `booked_revenue` groups it by program and due month. No names reach either.
16. **Ranges.** `revenue_summary` takes at most 731 days, `upcoming_events` at most 92, `capacity_and_pricing` looks ahead 90 days by default and at most 366. Over that, a tool error says so.
17. **CORS.** Only the two metadata documents send `Access-Control-Allow-Origin: *` (they are public and carry no credentials). claude.ai calls registration, token and `/mcp` from its servers. Not ruled on; kept (see the end).
18. **`origins`** (DNS-rebinding guard): `https://claude.ai`, the canonical origin, and the request's own origin. A request without `Origin` (server to server) passes, as the SDK does.
19. **Observability.** One `info` line per MCP tool call: `mcp tool=<name> user=<id> client=<client_id> ms=<n> outcome=<ok|refused|error>`. Never arguments, never tokens.
20. **Help text.** `/admin/connections` shows the connector URL to paste into claude.ai (`<canonical origin>/mcp`) above the list of connected apps.
21. **Authenticated requests get a higher limit (perigrin, 2026-12-05; confirmed as ruling 7).** A request that authenticates a person is counted against that person (`person:<tenant slug>:<user id>`, 300 a minute), not its IP, so studios behind claude.ai's shared addresses do not share a bucket. A credential buys that tier only after it is checked: the bearer path and session auth run first, then the limit. A credential the database knows but can't use (an expired or revoked token, an expired API key) still counts against its person, so claude.ai retrying a stale token never spends the shared IP's budget. A credential the database doesn't know is counted per IP (`badcred:<ip>`, 100 a minute), and once an IP is over that, its credential-bearing requests get 429 before any lookup. Paths that issue credentials (`@AUTH_PATHS`, including `oauth/token` and `oauth/register`) stay 10 a minute per IP whatever the request carries. Anonymous requests are unchanged (perigrin, ruling 7). The studio signup caps are not this limiter and do not change: one studio per address per day (`platform_settings.signups_per_ip_per_day`, #524, checked in `TenantPayment`) and the daily signup limit with its waitlist (#530, `SignupPlace`) both read the run's `__remote_address`, which is the same `$c->tx->remote_address` the limiter keys on. Every credential-bearing request is also counted per IP against `credip:<ip>`, 1000 a minute, before any lookup, so a flood of expired or revoked tokens still meets a per-address ceiling (perigrin, 2026-12-08).
22. **Refresh-token grace (perigrin, ruling 6).** When refresh token R0 is exchanged, R0 is marked `rotated_at` and stays usable until `now() < rotated_at + interval '30 seconds'`; at 30 seconds or later it is a reuse, which revokes the whole grant. Within the grace, presenting R0 again (same client, same tenant) is answered only while R0 is its grant's most recently rotated refresh token, i.e. the refresh token R0 bought has not itself been exchanged. Then, under a row lock on R0 and in one transaction, every live token of the grant (the pair R0 bought last) is revoked and a new pair is issued; R0's `rotated_at` is not moved, so the grace still ends 30 seconds after the first exchange. So one old token has at most one live pair at any moment and mints none after its grace. R0 presented when its successor has already been exchanged is a reuse, grace or not. The response is the same shape as any rotation (`expires_in => 3600`, a fresh 30-day refresh token).
23. **Metering (perigrin, 2026-12-07).** Tool calls create no workflow run (tools call DAOs, never `WorkflowRun->create`), so they never land on the `workflow_runs` meter. The magic link a person signs in with is an email and is metered as `email_sends` already, by `Notification->send_email`. Each successful MCP tool call is its own metered use on a new, unpriced `connector_tool_calls` meter, the one the metering design (`docs/superpowers/specs/2026-12-05-metering-design.md`, "What is metered") leaves to this plan, with the tool name as its label: Task 11c.

---

## File Structure

New:
- `lib/Registry/DAO/OAuthClient.pm`: registered clients; also defines `Registry::DAO::OAuthClient::Refused` (an `error` code and a sentence), which the three OAuth DAOs throw.
- `lib/Registry/DAO/OAuthAuthorizationCode.pm`: codes, PKCE check, single use.
- `lib/Registry/DAO/OAuthToken.pm`: access and refresh tokens, rotation, reuse detection, revocation, grants for a person.
- `lib/Registry/Utility/ReturnTo.pm`: `safe($value) -> path|undef`. Pure, no SQL.
- `lib/Registry/Controller/OAuth.pm`: metadata documents, register, authorize (GET and POST), token, revoke.
- `lib/Registry/Controller/Connections.pm`: `/admin/connections`.
- `lib/Registry/MCP.pm`: the server, the route action, the `auth` callback, `origins`, per-request logging.
- `lib/Registry/MCP/Tools.pm`: tool definitions (schemas, annotations, scopes, which are money tools) and their output shaping.
- `templates/oauth/consent.html.ep`, `templates/oauth/error.html.ep`, `templates/admin/connections/index.html.ep`.
- `sql/{deploy,revert,verify}/oauth-connector.sql`, `sql/{deploy,revert,verify}/users-finances.sql`.
- `sql/{deploy,revert,verify}/connector-tool-calls-meter.sql` (Task 11c).
- `t/lib/Test/Registry/Connector.pm`: ages a refresh token's rotation (Task 3); builds a tenant with an admin, a staff member, a finance staff member and a parent; walks the real OAuth endpoints to a token; makes MCP calls.

Modified: `cpanfile`, `cpanfile.snapshot`, `lib/Registry.pm` (tenant helper, bearer path, CSRF, canonical redirect, routes, `connector_origin` helper), `lib/Registry/Middleware/RateLimit.pm`, `lib/Registry/Controller/Auth.pm`, `lib/Registry/Controller/People.pm`, `lib/Registry/Controller/AdminDashboard.pm`, `lib/Registry/DAO/AdminDashboard.pm`, `lib/Registry/DAO/Event.pm`, `lib/Registry/DAO/Tenant.pm`, `lib/Registry/DAO/User.pm`, `lib/Registry/DAO/WorkflowSteps/AdminDashboardOverview.pm`, `templates/admin-dashboard/dashboard-overview.html.ep`, `templates/admin-dashboard/program_overview.html.ep`, `templates/admin/people/index.html.ep`, `sql/sqitch.plan`, `sql/test-schema.sql`, `t/database/revert-round-trip.t`.

## PR steps

| PR | Step | Tasks |
|---|---|---|
| 1 | C1.1 Dependencies, storage and the finances permission | 1 to 5 |
| 2 | C1.2 The authorization server | 6 to 10 |
| 3 | C1.3 The MCP endpoint and read tools | 11, 11b, 11c, 12 to 17 |
| 4 | C1.4 Acceptance | 18 to 20 |

---

## PR 1 — Step C1.1: Dependencies, storage and the finances permission

### Task 1: Pin MCP 0.15 and its dependencies (TIER_1)

**Files:**
- Modify: `cpanfile` (add `requires 'MCP', '== 0.15';`; raise `requires 'Mojolicious';` at line 18 to `'>= 9.41'`), `cpanfile.snapshot` (regenerated by `carton install`)
- Test: `t/unit/mcp-dependency-pinned.t`

**Interfaces:**
- Produces: `MCP::Server`, `MCP::Tool`, `MCP::Server::Transport::HTTP`, `MCP::Client` and `MCP::Constants` load under `carton exec`. The pin is exact in `cpanfile` as well as the snapshot, because the Dockerfile installs from `cpanfile` with `cpanm --installdeps` and never reads the snapshot (`Dockerfile:20-24`).

- [ ] **Step 1: Write the failing test**

```perl
subtest 'MCP is pinned at 0.15 in the cpanfile and the snapshot' => sub {
    require MCP;
    is MCP->VERSION, '0.15';
    like path('cpanfile')->slurp, qr/^requires 'MCP', '== 0\.15';$/m;
    like path('cpanfile.snapshot')->slurp, qr/^  MCP-0\.15$/m;
};
subtest 'Mojolicious meets what MCP 0.15 requires' => sub {
    ok Mojolicious->VERSION >= 9.41;
};
```

- [ ] **Step 2: Run it**: `carton exec prove -l t/unit/mcp-dependency-pinned.t`. Expected: FAIL, `Can't locate MCP.pm`.
- [ ] **Step 3: Edit `cpanfile`; run `carton install`.** Expected: the snapshot gains `MCP-0.15`, `JSON-Schema-Tiny-0.034` or later, `IPC-Run`, and Mojolicious 9.41 or later; CryptX stays 0.087.
- [ ] **Step 4: Run it, then `make test`.** Expected: PASS. The Mojolicious bump touches the whole app, so the full suite is the check.
- [ ] **Step 5: Commit** `Pin MCP 0.15 and the Mojolicious it needs`.

### Task 2: OAuth tables in every schema, and registered clients (TIER_2)

**Files:**
- Create: `sql/deploy/oauth-connector.sql` (+revert, +verify), `lib/Registry/DAO/OAuthClient.pm`. Modify: `sql/sqitch.plan` (`oauth-connector [metering-subscription-replaceable]`, at the end), `sql/test-schema.sql`, `t/database/revert-round-trip.t` (`oauth-connector` appended, one slug added).
- Test: `t/database/oauth-tables.t`, `t/dao/oauth-client.t`

**Interfaces:**
- Schema, in `registry` and every tenant schema (copied with `%I` as `passwordless-auth.sql` does; `clone_schema` then gives new tenants the tables, `lib/Registry/DAO/Tenant.pm:1297`):
  - `oauth_clients (id uuid PK DEFAULT gen_random_uuid(), client_name text NOT NULL CHECK (length(client_name) BETWEEN 1 AND 200), redirect_uris text[] NOT NULL CHECK (cardinality(redirect_uris) BETWEEN 1 AND 10), created_at timestamptz NOT NULL DEFAULT now())`
  - `oauth_authorization_codes (id uuid PK, code_hash text NOT NULL UNIQUE, client_id uuid NOT NULL REFERENCES oauth_clients ON DELETE CASCADE, user_id uuid NOT NULL REFERENCES users ON DELETE CASCADE, tenant_id uuid NOT NULL, redirect_uri text NOT NULL, code_challenge text NOT NULL, scopes text[] NOT NULL, resource text NOT NULL, expires_at timestamptz NOT NULL, consumed_at timestamptz, created_at timestamptz NOT NULL DEFAULT now())`
  - `oauth_tokens (id uuid PK, token_hash text NOT NULL UNIQUE, kind text NOT NULL CHECK (kind IN ('access','refresh')), grant_id uuid NOT NULL, client_id uuid NOT NULL REFERENCES oauth_clients ON DELETE CASCADE, user_id uuid NOT NULL REFERENCES users ON DELETE CASCADE, tenant_id uuid NOT NULL, scopes text[] NOT NULL, resource text NOT NULL, expires_at timestamptz NOT NULL, rotated_at timestamptz, revoked_at timestamptz, last_used_at timestamptz, created_at timestamptz NOT NULL DEFAULT now())`, indexed on `grant_id` and `user_id`. CHECK `rotated_at IS NULL OR kind = 'refresh'`.
- Produces:
  - `Registry::DAO::OAuthClient->register($db, \%metadata) -> OAuthClient`. Accepts `client_name` (required after trimming; 1 to 200 characters) and `redirect_uris` (call 6). Accepts `grant_types` only within `authorization_code`, `refresh_token`, and `response_types` only `code`. Ignores any other key. It prunes unused clients older than 24 hours (call 2) in the same transaction. Throws `Refused` with `error` `invalid_redirect_uri` or `invalid_client_metadata` and a sentence.
  - `->find_client($db, $client_id) -> OAuthClient|undef` (undef for a non-uuid)
  - `$client->allows_redirect($uri) -> bool`: exact string match against `redirect_uris`
  - `$client->as_registration -> HASH`: the RFC 7591 response body (`client_id`, `client_id_issued_at`, `client_name`, `redirect_uris`, `grant_types => [authorization_code refresh_token]`, `response_types => ['code']`, `token_endpoint_auth_method => 'none'`)
  - `Registry::DAO::OAuthClient::Refused`: `->throw($error, $sentence)`, readers `error` and `description`

- [ ] **Step 1: Write the failing tests**

```perl
# t/database/oauth-tables.t
subtest 'the oauth tables exist in registry and in a tenant provisioned after the change' => sub {
    ok to_regclass($db, "$_.oauth_tokens") for 'registry', $new_tenant->slug;
};
subtest 'a refresh-only column on an access token is refused' => sub {
    throws_ok { insert_token( kind => 'access', rotated_at => \'now()' ) } qr/check/;
};
subtest 'revert drops them from every schema' => sub { ... };

# t/dao/oauth-client.t
subtest 'registers a client with https and loopback redirect uris' => sub {
    my $c = OAuthClient->register( $db, { client_name => 'Claude', redirect_uris => [ 'https://claude.ai/api/mcp/auth_callback', 'http://localhost:33418/callback' ] } );
    is $c->as_registration->{token_endpoint_auth_method}, 'none';
    ok $c->allows_redirect('https://claude.ai/api/mcp/auth_callback');
    ok !$c->allows_redirect('https://claude.ai/api/mcp/auth_callback/');
};
subtest 'loopback redirect uris are accepted in production mode too' => sub { ... };   # ruling 4: $t->app->mode('production'), http://localhost:33418/callback and http://127.0.0.1:8080/cb register
subtest 'refuses redirect uris it cannot trust' => sub {
    refused_with( 'invalid_redirect_uri', redirect_uris => [$_] ) for
        'http://claude.ai/cb', 'https://claude.ai/cb#x', 'https://u:p@claude.ai/cb', 'javascript:alert(1)', 'http://localhost.evil.com/cb', '';
    refused_with( 'invalid_redirect_uri', redirect_uris => [] );
};
subtest 'refuses names it cannot show' => sub {
    refused_with( 'invalid_client_metadata', client_name => '' );
    refused_with( 'invalid_client_metadata', client_name => 'x' x 201 );
    refused_with( 'invalid_client_metadata', grant_types => ['implicit'] );
};
subtest 'stores a name holding markup as text' => sub {
    is OAuthClient->register( $db, { client_name => '<script>x</script>', redirect_uris => [$ok] } )->client_name, '<script>x</script>';
};
subtest 'prunes unused clients older than a day, keeps used ones' => sub { ... };
```

- [ ] **Step 2: Run them**: `carton exec prove -l t/database/oauth-tables.t t/dao/oauth-client.t`. Expected: FAIL.
- [ ] **Step 3: Write the migration and `OAuthClient`.** Validate a redirect URI with `Mojo::URL`. Accept scheme `https` with a host, or scheme `http` with host exactly `localhost` or `127.0.0.1` and any port, in every mode. Refuse any `userinfo` or `fragment`.
- [ ] **Step 4: Run them, then `carton exec prove -l t/database/`.** Expected: PASS.
- [ ] **Step 5: `make test-schema`; commit** `OAuth clients, codes and tokens live in every tenant schema`.

### Task 3: Codes and tokens: PKCE, rotation, reuse, revocation (TIER_2)

**Files:**
- Create: `lib/Registry/DAO/OAuthAuthorizationCode.pm`, `lib/Registry/DAO/OAuthToken.pm`, `t/lib/Test/Registry/Connector.pm` (`rotated_seconds_ago` only; Task 4 adds the rest)
- Test: `t/dao/oauth-code.t`, `t/dao/oauth-token.t`

**Interfaces:**
- Consumes: Task 2's tables, `OAuthClient`, `Refused`.
- Produces:
  - `OAuthAuthorizationCode->issue($db, { client_id, user_id, tenant_id, redirect_uri, code_challenge, scopes => [..], resource }) -> $plaintext` (`roc_`, 60 s). Refuses a `code_challenge` that is not 43 characters of base64url.
  - `OAuthAuthorizationCode->redeem($db, $plaintext, { client_id, redirect_uri, code_verifier, tenant_id, resource? }) -> { grant_id, user_id, scopes, resource }`. It consumes the code atomically (`UPDATE ... WHERE consumed_at IS NULL RETURNING`). A verifier must match `\A[A-Za-z0-9\-._~]{43,128}\z` and `encode_base64url(sha256($verifier)) eq code_challenge`. `grant_id` is the code row's id (call 4). Every failure throws `Refused('invalid_grant', ...)`. A second redeem of a consumed code also revokes that grant's tokens.
  - `OAuthToken->issue_pair($db, { grant_id, client_id, user_id, tenant_id, scopes, resource }) -> { access_token, refresh_token, token_type => 'Bearer', expires_in => 3600, scope => 'registry:read' }`
  - `OAuthToken->authenticate($db, $plaintext, $tenant_id) -> OAuthToken|undef`: an access token, unrevoked, unexpired, with this `tenant_id`. It sets `last_used_at`. This is the only place a presented token is judged.
  - `OAuthToken->rotate($db, $refresh_plaintext, { client_id, tenant_id }) -> pair` (as `issue_pair`). It marks the old refresh token `rotated_at` atomically and revokes that grant's live access tokens. A refresh token already rotated is handled as call 22 says: within 30 seconds of its `rotated_at`, and while it is its grant's most recently rotated refresh token, it revokes the grant's live tokens and returns a new pair; otherwise it revokes the grant and throws `Refused('invalid_grant')`. Expired, revoked, another client's or another tenant's tokens throw `Refused('invalid_grant')` and change nothing.
  - `OAuthToken->revoke_presented($db, $plaintext, $client_id) -> bool`: revokes the grant when the token (either kind) belongs to that client. It answers false for an unknown token and changes nothing.
  - `OAuthToken->revoke_grant($db, $grant_id, $user_id) -> int`: only that person's grant
  - `OAuthToken->grants_for_user($db, $user_id) -> [ { grant_id, client_name, scopes, connected_at, last_used_at } ]`: grants with a live (unrevoked, unexpired) refresh token, newest first
  - Fields readable on a token: `id grant_id client_id user_id tenant_id scopes resource kind expires_at`
  - Every write method joins a transaction its caller holds (`my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef`, as `MeteringEvent->record` does) and compares times with SQL `now()`, so a caller's transaction fixes the clock.
  - `Test::Registry::Connector::rotated_seconds_ago($db, $refresh_plaintext, $seconds)`: sets that token's `rotated_at` to `now() - $seconds seconds` through `OAuthToken`'s own `update`, matched by `sha256_hex` of the plaintext. Test-only.

- [ ] **Step 1: Write the failing tests**

```perl
# t/dao/oauth-code.t
subtest 'redeems once with the right verifier' => sub {
    my $code = Code->issue( $db, { %bind, code_challenge => s256($verifier) } );
    like $code, qr/\Aroc_[A-Za-z0-9_-]{43}\z/;
    is Code->redeem( $db, $code, { %match, code_verifier => $verifier } )->{user_id}, $admin->id;
};
subtest 'refuses the wrong verifier, client, redirect uri, tenant or resource' => sub { ... };   # each invalid_grant
subtest 'refuses a verifier of the wrong shape and a plain challenge' => sub {
    refused { Code->issue( $db, { %bind, code_challenge => $verifier } ) };  # 'plain' is the verifier itself
    refused { Code->redeem( $db, $code, { %match, code_verifier => 'short' } ) } 'invalid_grant';
};
subtest 'an expired code is refused' => sub { ... };                     # expires_at moved back 61 s through the DAO's own update
subtest 'a second redeem is refused and revokes the grant it issued' => sub {
    my $r = Code->redeem(...); my $pair = Token->issue_pair( $db, { %$r, ... } );
    refused { Code->redeem( $db, $code, \%match ) } 'invalid_grant';
    ok !Token->authenticate( $db, $pair->{access_token}, $tenant_id );
};

# t/dao/oauth-token.t
subtest 'an access token authenticates in its tenant only' => sub {
    ok  Token->authenticate( $db, $pair->{access_token}, $tenant_id );
    ok !Token->authenticate( $db, $pair->{access_token}, $other_tenant_id );
    ok !Token->authenticate( $db, $pair->{refresh_token}, $tenant_id ), 'a refresh token is not an access token';
};
subtest 'an expired or revoked access token does not authenticate' => sub { ... };
subtest 'rotation issues a new pair and retires the old' => sub {
    my $new = Token->rotate( $db, $pair->{refresh_token}, \%who );
    isnt $new->{refresh_token}, $pair->{refresh_token};
    ok !Token->authenticate( $db, $pair->{access_token}, $tenant_id );
    ok  Token->authenticate( $db, $new->{access_token}, $tenant_id );
};
subtest 'a rotated refresh token presented again within 30 seconds returns a new pair and retires the pair it first bought' => sub {
    my $first = Token->rotate( $db, $old, \%who );
    my $tx    = $db->begin;                                     # one transaction, so both statements read the same now()
    rotated_seconds_ago( $db, $old, 29 );
    my $again = Token->rotate( $db, $old, \%who );              # exactly 29 s after the exchange: the grace
    $tx->commit;
    ok !Token->authenticate( $db, $first->{access_token}, $tenant_id );
    ok  Token->authenticate( $db, $again->{access_token}, $tenant_id );
    refused { Token->rotate( $db, $first->{refresh_token}, \%who ) } 'invalid_grant';   # retired, not rotated: refused, grant kept
    ok  Token->authenticate( $db, $again->{access_token}, $tenant_id );
};
subtest 'the grace never leaves two live pairs from one old token' => sub { ... };   # three retries right after the exchange, no aging needed: only the last pair authenticates; grants_for_user lists one grant
subtest 'within the grace, an old token whose successor was already exchanged is a reuse' => sub { ... };   # rotate old, rotate new, then old at once: invalid_grant, grant revoked
subtest 'reusing a rotated refresh token revokes the whole grant' => sub {
    Token->rotate( $db, $old, \%who );
    my $tx = $db->begin;                                        # same now() for the aging and the reuse
    rotated_seconds_ago( $db, $old, 30 );
    refused { Token->rotate( $db, $old, \%who ) } 'invalid_grant';   # exactly 30 s: the boundary is a reuse
    $tx->commit;                                                # the revocation is kept
    ok !Token->authenticate( $db, $newest->{access_token}, $tenant_id );
    is_deeply Token->grants_for_user( $db, $admin->id ), [];
};
subtest 'another client cannot rotate or revoke the token' => sub { ... };
subtest 'revoking a person\'s grant leaves other people\'s grants' => sub { ... };
subtest 'only hashes are stored' => sub {
    my $row = Token->find( $db, { grant_id => $g } );
    unlike join( ' ', values %$row ), qr/\Q$pair->{access_token}\E/;
};
```

- [ ] **Step 2: Run them**: `carton exec prove -l t/dao/oauth-code.t t/dao/oauth-token.t`. Expected: FAIL.
- [ ] **Step 3: Implement both DAOs.** Hash with `sha256_hex`, generate with `Crypt::URandom::urandom(32)` and `encode_base64url`, as `ApiKey->generate` does. Write each single-use transition as one conditional `UPDATE ... RETURNING`, so two racing callers cannot both win. The grace path (call 22) takes `SELECT ... FOR UPDATE` on the old refresh row, so two retries in the grace are serialised and the second retires the first's pair. The 30 s comparison is in SQL against `now()`, never Perl's clock or `clock_timestamp()`, so the tests above pin 29 s and 30 s exactly, with no sleep and no dependence on wall-clock timing. A `Refused` inside the test's transaction is thrown after the grant's tokens are revoked, and the test commits, so `Refused` must not be a reason the DAO rolls back its own revocation.
- [ ] **Step 4: Run them.** Expected: PASS.
- [ ] **Step 5: Commit** `OAuth codes redeem once with PKCE; refresh tokens rotate, a retry within 30 seconds is answered, and a later reuse ends the grant`.

### Task 4: The finances permission (TIER_2)

**Files:**
- Create: `sql/deploy/users-finances.sql` (+revert, +verify). Modify: `t/lib/Test/Registry/Connector.pm` (`connector_tenant`), `lib/Registry/DAO/Tenant.pm` (next to `role_in`, `:362-384`), `lib/Registry/DAO/User.pm` (field and `set_finances`, next to `change_role`, `:304-358`), `lib/Registry/Controller/People.pm`, `templates/admin/people/index.html.ep`, `lib/Registry.pm` (route in the `$admin_only` group, `:1283-1298`), `sql/sqitch.plan` (`users-finances [oauth-connector]`), `sql/test-schema.sql`, `t/database/revert-round-trip.t` (`users-finances` appended, one slug added).
- Test: `t/dao/finances-permission.t`, `t/controller/people-finances.t`

**Interfaces:**
- Schema: `users.finances boolean NOT NULL DEFAULT false` in `registry` and every tenant schema (call 13; perigrin, ruling 1).
- Produces:
  - `Registry::DAO::Tenant->can_see_finances($db, $slug, $user_id) -> 0|1`: 1 when `role_in` is `admin`, or `role_in` is `staff` and that schema's `users.finances` is true; 0 otherwise, including no role. Read live on every call; never cached.
  - `$user->set_finances($db, $bool, $acting_user) -> User`. Croaks `Only an administrator can grant or revoke finances` unless the acting user's role here is `admin`. When granting, croaks `Finances is a permission for staff` unless the target's role here is `staff`. Revoking is always allowed. It is idempotent.
  - Route `POST /admin/people/:id/finances` → `people#finances`, name `admin_people_finances`, in `$admin_only`, form field `finances` (`1` or `0`).
  - `Test::Registry::Connector::connector_tenant($db, $slug) -> { tenant, admin, staff, finance_staff, parent }`: a provisioned tenant whose members are made with the existing fixtures and `join_tenant`, `finance_staff` granted through `set_finances`.

- [ ] **Step 1: Write the failing tests**

```perl
# t/dao/finances-permission.t
subtest 'admins see finances without the flag' => sub { ok Tenant->can_see_finances( $db, $slug, $p->{admin}->id ) };
subtest 'staff see finances only when granted' => sub {
    ok !Tenant->can_see_finances( $db, $slug, $p->{staff}->id );
    ok  Tenant->can_see_finances( $db, $slug, $p->{finance_staff}->id );
};
subtest 'parents and strangers never do, even with the flag set' => sub { ... };   # a parent's flag forced true through the DAO's update
subtest 'only an admin can grant or revoke' => sub {
    throws_ok { $p->{staff}->set_finances( $db, 1, $p->{finance_staff} ) } qr/Only an administrator/;
};
subtest 'finances cannot be granted to a parent' => sub { throws_ok { ... } qr/permission for staff/ };
subtest 'a revoke takes effect on the next check' => sub { ... };
subtest 'a staff member local to the tenant schema can hold it' => sub { ... };   # no registry.tenant_users row

# t/controller/people-finances.t
subtest 'an admin grants and revokes finances on the people screen' => sub { ... };
subtest 'staff are refused the finances route' => sub { $t->post_ok( "/admin/people/$id/finances" => form => { finances => 1 } )->status_is(403) };
subtest 'the finances control is shown to admins on staff rows only' => sub { ... };
```

- [ ] **Step 2: Run them**: `carton exec prove -l t/dao/finances-permission.t t/controller/people-finances.t`. Expected: FAIL.
- [ ] **Step 3: Write the migration, the DAO methods, the action and the control** (a checkbox and a `btn btn-secondary` in a `<form>` on each staff row, shown only when `$me->{role} eq 'admin'`, labelled `Can see finances`).
- [ ] **Step 4: Run them, then `carton exec prove -l t/controller/people*.t t/dao/`.** Expected: PASS.
- [ ] **Step 5: `make test-schema`; commit** `Admins can let a staff member see finances`.

### Task 5: The dashboard shows money only to those who may see it (TIER_2)

**Files:**
- Modify:
  - `lib/Registry/DAO/WorkflowSteps/AdminDashboardOverview.pm` (`prepare_template_data`, `:17-33`, which must decide `can_see_finances` before its `section` branch; `_load_full_dashboard`, `:93-123`; `_load_section`'s `program_overview` branch, `:126-133`);
  - `templates/admin-dashboard/dashboard-overview.html.ep` (the Monthly Revenue card, `:135-156`);
  - `templates/admin-dashboard/program_overview.html.ep` (session revenue `:58`, program revenue `:70`);
  - `lib/Registry/Controller/AdminDashboard.pm` (`program_overview`, `:14-24`; `outstanding_instalments`, `:54-72`; `export_data`, `:98-153`);
  - `lib/Registry/DAO/AdminDashboard.pm` (`program_overview`, `:186-218`; `get_export_data`, `:350-370`).
- Test: `t/controller/dashboard-money-needs-finances.t`

**Interfaces:**
- Consumes: `Tenant->can_see_finances` (Task 4); in the workflow step, the run's `user_id` and `__tenant_slug` (stamped by `lib/Registry/Controller/Workflows.pm:185-200`); in the controller, `$self->tenant` and `current_user`.
- Produces:
  - Template variable `can_see_finances`. Without it the overview's `monthly_revenue` is absent from `overview_stats`, not just hidden, and the card is not rendered.
  - `AdminDashboard->program_overview($db, $range = 'all', %opt)`: with `finances => 0` every program row and session row has no `revenue` key. Without the option it is unchanged (finances assumed), so existing callers and tests keep their figures. The program overview, from the step's full page, its `?section=program_overview` reload and `GET /admin/dashboard/program_overview`, passes `finances => $can_see_finances`; the template prints the revenue spans only when the key exists.
  - `AdminDashboard->get_export_data($db, $type, %opt)`: with `finances => 0` the `enrollments` rows have no `paid_cents` key, so the CSV has no such column. `export_data` passes it.
  - `GET /admin/dashboard/outstanding_instalments` answers 403 `Forbidden` without it.
  - The billing pages under `$admin_only` are unchanged.
  - A private controller `method _can_see_finances () -> 0|1` reads `Tenant->can_see_finances($self->dao('registry')->db, $self->tenant, $current_user->{id})` and is the controller's one call to it.

- [ ] **Step 1: Write the failing test**

```perl
subtest 'plain staff see no revenue card and no revenue figure' => sub {
    as( $p->{staff} )->get_ok('/admin/dashboard')->status_is(200)->element_exists_not('#monthly-revenue')->content_unlike(qr/USD \d/);
};
subtest 'staff with finances and admins see this month\'s revenue' => sub { ... };   # seeded with Test::Registry::AdminData::paid_booking
subtest 'plain staff see no program or session revenue in the program overview' => sub {
    as( $p->{staff} )->get_ok('/admin/dashboard/program_overview')->status_is(200)->element_exists_not('.session-revenue')->content_unlike(qr/Revenue:/);
    # and the step's own reload, /admin/dashboard?section=program_overview, the same
};
subtest 'staff with finances see program and session revenue' => sub { ... };
subtest 'the enrolment export has no paid_cents for plain staff' => sub {
    as( $p->{staff} )->get_ok('/admin/dashboard/export?type=enrollments&format=json')->status_is(200);
    ok !grep { exists $_->{paid_cents} } $t->tx->res->json->@*;   # CSV: no paid_cents header
};
subtest 'staff with finances and admins get paid_cents in the export' => sub { ... };
subtest 'plain staff are refused the outstanding instalments panel' => sub {
    as( $p->{staff} )->get_ok('/admin/dashboard/outstanding_instalments')->status_is(403);
};
subtest 'staff with finances see the outstanding instalments panel' => sub { ... };
subtest 'revoking finances hides both on the next request' => sub { ... };   # card, panel, program revenue and export column
```

- [ ] **Step 2: Run it**: `carton exec prove -l t/controller/dashboard-money-needs-finances.t`. Expected: FAIL.
- [ ] **Step 3: Implement.** Give the revenue card `id="monthly-revenue"`.
- [ ] **Step 4: Run it, then `carton exec prove -l t/controller/admin-dashboard*.t t/controller/outstanding-instalments-screen.t t/dao/admin-dashboard*.t t/dao/program-overview-sessions.t t/e2e/admin-program-management.t t/priceops/after-school-and-camp.t t/priceops/day-one.t t/user-journeys/jordan/`.** Expected: PASS (those tests sign in as admins; any that assert revenue or `paid_cents` for a staff member is updated to grant `finances` first, and the commit says which).
- [ ] **Step 5: Commit** `The dashboard's revenue, program revenue, export payments and owed instalments need the finances permission`.

---

## PR 2 — Step C1.2: The authorization server

### Task 6: Connector paths, metadata and dynamic registration (TIER_2)

**Files:**
- Create: `lib/Registry/Controller/OAuth.pm` (`protected_resource`, `authorization_server`, `register`)
- Modify: `lib/Registry.pm`:
  - the tenant helper skips the `X-As-Tenant`/`as-tenant` branch (`:320-327`) when the path is a connector path;
  - the CSRF hook (`:860-905`) returns early for `/mcp`, `/oauth/token`, `/oauth/register` and `/oauth/revoke`;
  - the canonical redirect (`:984-1020`) returns early for connector paths;
  - new helper `connector_origin`;
  - routes declared with the auth routes (`:1300-1317`), before the `/:workflow` catch-all (`:1353`).
- Modify: `lib/Registry/Middleware/RateLimit.pm` (`@AUTH_PATHS`, `:20`: add `oauth/token`, `oauth/register`).
- Test: `t/controller/oauth-metadata.t`, `t/controller/oauth-register.t`

**Interfaces:**
- Consumes: `OAuthClient->register` (Task 2).
- Produces:
  - A connector path is `^/mcp\z`, `^/oauth/` or `^/\.well-known/oauth-`. Write one `my sub is_connector_path ($path)` in `lib/Registry.pm`, used by the three hooks.
  - Helper `$c->connector_origin -> 'https://sacp.example.com'` (call 7). It reads `Tenant->find($c->dao('registry')->db, { slug => $c->tenant })`.
  - `GET /.well-known/oauth-protected-resource` and `GET /.well-known/oauth-protected-resource/mcp` → `$server->oauth_metadata(resource => "$origin/mcp", authorization_servers => [$origin], scopes_supported => ['registry:read'], bearer_methods_supported => ['header'])`. The server is `Registry::MCP->server`; until Task 11 builds it, the controller builds the same hash directly, and Task 11 switches it.
  - `GET /.well-known/oauth-authorization-server` → `{ issuer => $origin, authorization_endpoint => "$origin/oauth/authorize", token_endpoint => "$origin/oauth/token", registration_endpoint => "$origin/oauth/register", revocation_endpoint => "$origin/oauth/revoke", response_types_supported => ['code'], grant_types_supported => [qw(authorization_code refresh_token)], code_challenge_methods_supported => ['S256'], token_endpoint_auth_methods_supported => ['none'], revocation_endpoint_auth_methods_supported => ['none'], scopes_supported => ['registry:read'] }`
  - Both metadata documents send `Access-Control-Allow-Origin: *` and `Cache-Control: no-store`.
  - `POST /oauth/register` (JSON body) → 201 with `$client->as_registration`; a refusal is 400 `{ error, error_description }`.

- [ ] **Step 1: Write the failing tests**

```perl
# t/controller/oauth-metadata.t  (local $ENV{REGISTRY_BASE_DOMAINS} = 'localhost')
subtest 'the protected-resource document names the tenant\'s canonical host' => sub {
    $t->get_ok( '/.well-known/oauth-protected-resource' => { Host => 'sacp.localhost' } )->status_is(200)
      ->json_is( '/resource' => 'http://sacp.localhost/mcp' )->json_is( '/authorization_servers/0' => 'http://sacp.localhost' )
      ->json_is( '/scopes_supported' => ['registry:read'] )->header_is( 'Access-Control-Allow-Origin' => '*' );
    $t->get_ok( '/.well-known/oauth-protected-resource/mcp' => { Host => 'sacp.localhost' } )->json_is( '/resource' => 'http://sacp.localhost/mcp' );
};
subtest 'the authorization-server document offers S256 only' => sub {
    ...->json_is( '/code_challenge_methods_supported' => ['S256'] )->json_is( '/issuer' => 'http://sacp.localhost' );
};
subtest 'a verified custom domain is the canonical host' => sub { ... };          # tenant canonical_domain set through TenantDomain->set_primary
subtest 'metadata on a non-canonical host names the canonical one and is not redirected' => sub {
    $t->get_ok( '/.well-known/oauth-authorization-server' => { Host => 'sacp.localhost' } )->status_is(200)->json_is( '/issuer' => 'http://studio.example' );
};
subtest 'as-tenant cookie cannot move the metadata to another tenant' => sub { ... };   # signed in as Alex (operator), cookie names another tenant

# t/controller/oauth-register.t
subtest 'registration returns a public client' => sub {
    $t->post_ok( '/oauth/register' => { Host => $h } => json => { client_name => 'Claude', redirect_uris => [$cb], token_endpoint_auth_method => 'client_secret_post' } )
      ->status_is(201)->json_is( '/token_endpoint_auth_method' => 'none' )->json_has('/client_id')->json_hasnt('/client_secret');
};
subtest 'registration needs no CSRF token' => sub { ... };                         # plain Test::Mojo, no session
subtest 'invalid redirect uris are refused with invalid_redirect_uri' => sub { ... };
subtest 'a client registered at one tenant does not exist at another' => sub { ... };
subtest 'registration is limited to the login tier' => sub {
    local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 0;
    register() for 1 .. 10;
    $t->post_ok( '/oauth/register' => ... )->status_is(429);
};
```

- [ ] **Step 2: Run them**: `carton exec prove -l t/controller/oauth-metadata.t t/controller/oauth-register.t`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run them, then `carton exec prove -l t/controller/tenant-resolution.t t/security/ t/unit/rate-limit*.t`.** Expected: PASS.
- [ ] **Step 5: Commit** `Each tenant publishes OAuth metadata and accepts dynamic registration at its canonical host`.

### Task 7: Login returns to where it was asked from (TIER_2)

**Files:**
- Create: `lib/Registry/Utility/ReturnTo.pm`
- Modify: `lib/Registry/Controller/Auth.pm`:
  - `login` (`:18-20`) stores the value;
  - `complete_magic_link` (`:152-208`) and `magic_link_complete_by_hash` (`:233-288`) land on it;
  - `webauthn_auth_complete` (`:477-549`) returns it.
- Test: `t/unit/return-to.t`, `t/controller/login-return-to.t`

**Interfaces:**
- Produces:
  - `Registry::Utility::ReturnTo::safe($value) -> $path|undef`. It returns the value only when it is at most 2048 characters, starts with one `/` not followed by `/` or `\`, contains no `\`, no control character and no `://`, and `Mojo::URL->new($value)` has no scheme and no host.
  - `GET /auth/login?return_to=...` sets `session(return_to => safe(...))` or deletes it.
  - Auth controller private `method _landing () -> $path`: deletes `session('return_to')` and returns `safe(...) // '/'`. The two magic-link completions `redirect_to($self->_landing)` (invites still go to `/auth/register-passkey`). Passkey completion renders `{ ok => 1, redirect_to => $self->_landing }`.

- [ ] **Step 1: Write the failing tests**

```perl
# t/unit/return-to.t
is ReturnTo::safe('/oauth/authorize?client_id=x&state=y'), '/oauth/authorize?client_id=x&state=y';
is ReturnTo::safe($_), undef, "refuses $_" for
    'https://evil.com/', '//evil.com/', '/\\evil.com', '\\\\evil.com', 'javascript:alert(1)', "/x\r\nSet-Cookie: a", 'oauth/authorize', '/' . ( 'a' x 2048 ), '';

# t/controller/login-return-to.t
subtest 'a magic link completed in the requesting browser lands on return_to' => sub {
    $t->get_ok("/auth/login?return_to=$enc")->status_is(200);
    request_magic_link($t, $email); verify_by_link($t2, $plaintext);   # the link opened elsewhere
    $t->post_ok("/auth/magic/poll/$hash/complete")->status_is(302)->header_is( Location => $return_to );
};
subtest 'a magic link completed by its own link lands on return_to in that browser' => sub { ... };
subtest 'passkey completion returns redirect_to' => sub { ... };          # webauthn ceremony as t/controller/webauthn.t drives it; no browser button is wired (ruling 2)
subtest 'an off-host or absolute return_to falls back to /' => sub {
    $t->get_ok('/auth/login?return_to=https%3A%2F%2Fevil.com%2F'); ... ->header_is( Location => '/' );
};
subtest 'a session return_to altered after login is checked again when used' => sub { ... };   # session set directly in a test hook to //evil.com
subtest 'an invite still goes to passkey registration' => sub { ... };
subtest 'return_to is used once' => sub { ... };
```

- [ ] **Step 2: Run them**: `carton exec prove -l t/unit/return-to.t t/controller/login-return-to.t`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run them, then `carton exec prove -l t/controller/auth.t t/controller/register-passkey.t t/controller/webauthn.t t/integration/auth-flow.t t/auth/`.** Expected: PASS.
- [ ] **Step 5: Commit** `Login returns to a validated same-host path instead of always to /`.

### Task 8: Authorize and the consent screen (TIER_2)

**Files:**
- Modify: `lib/Registry/Controller/OAuth.pm` (`authorize`, `decide`), `lib/Registry.pm` (routes `GET /oauth/authorize` → `o_auth#authorize`, `POST /oauth/authorize` → `o_auth#decide`)
- Create: `templates/oauth/consent.html.ep`, `templates/oauth/error.html.ep`
- Test: `t/controller/oauth-authorize.t`

**Interfaces:**
- Consumes: `OAuthClient->find_client`, `allows_redirect`, `OAuthAuthorizationCode->issue`, `Tenant->can_see_finances`, `connector_origin`, Task 7's `return_to`.
- Produces:
  - Parameters: `response_type=code`, `client_id`, `redirect_uri`, `code_challenge`, `code_challenge_method=S256`, `state`, optional `scope` (only `registry:read`; absent means `registry:read`), optional `resource` (call 8).
  - An unknown `client_id`, or a `redirect_uri` the client did not register, renders `oauth/error` with status 400 and never redirects.
  - Every other refusal redirects to `redirect_uri` with `error` (`invalid_request`, `unsupported_response_type`, `invalid_scope`, `access_denied`) and the `state`. A missing challenge or `code_challenge_method` other than `S256` is `invalid_request`.
  - No session: 302 to `/auth/login?return_to=<url-escaped path and query>`.
  - A signed-in person whose `tenant_role` is not `admin` or `staff` gets 403 `oauth/error`: `Only staff and administrators of <tenant name> can connect apps.`
  - Consent (GET, 200): the client name escaped, then ` (unverified: the name this app gave itself)`; the tenant's name; the person's name and email. Then the plain-words list: `Read your programs, classes, sessions and schedule`, `Read enrolment and booking counts, capacity and waitlists`, and when `can_see_finances` `Read your revenue, refunds, money owed and prices`. Then the closing line `It cannot change anything in Registry.` The Approve and Deny buttons are a `btn btn-primary` and a `btn btn-secondary` in one `<form method="POST" action="/oauth/authorize">` that carries the parameters as hidden fields.
  - POST `decision=approve` validates everything again (call 10), issues a code for this host's tenant and this person, and 302s to `redirect_uri?code=...&state=...`. `decision=deny` 302s with `error=access_denied&state=...`. CSRF applies.

- [ ] **Step 1: Write the failing test**

```perl
subtest 'logged out: sent to login with return_to' => sub {
    $t->get_ok("/oauth/authorize?$q" => { Host => $h })->status_is(302)->header_like( Location => qr{^/auth/login\?return_to=%2Foauth%2Fauthorize%3F} );
};
subtest 'logged in admin: consent names the client as unverified, the tenant and the person' => sub {
    ...->status_is(200)->text_like( '.consent-client' => qr/\(unverified: the name this app gave itself\)/ )->content_like(qr/\Q$p->{admin}->email\E/)->content_like(qr/revenue/);
};
subtest 'plain staff are told it is read-only and see no money line' => sub { ...->content_unlike(qr/revenue/) };
subtest 'approve redirects with a code and the state' => sub {
    $t->post_ok( '/oauth/authorize' => { Host => $h } => form => { %params, decision => 'approve' } )->status_is(302)
      ->header_like( Location => qr{^\Q$cb\E\?code=roc_[A-Za-z0-9_-]{43}&state=xyz\z} );
};
subtest 'deny redirects with access_denied' => sub { ... };
subtest 'an unregistered redirect_uri is shown an error and never redirected to' => sub { ...->status_is(400)->header_is( Location => undef ) };
subtest 'plain and missing PKCE are refused' => sub { ... };          # code_challenge_method=plain; no code_challenge
subtest 'implicit grant is refused' => sub { ... };                   # response_type=token -> unsupported_response_type
subtest 'a parent cannot complete consent' => sub { ...->status_is(403) };
subtest 'the consent POST needs CSRF' => sub { ... };                 # plain Test::Mojo post without a token -> 403
subtest 'tampered hidden fields are validated again on POST' => sub { ... };   # redirect_uri swapped to an unregistered one -> 400 page
subtest 'as-tenant cookie cannot move consent to another tenant' => sub { ... };   # Alex at sacp's host with as-tenant=other: code row's tenant_id is sacp's
subtest 'a client name holding markup is shown as text' => sub { ...->content_unlike(qr/<script>x/) };
subtest 'a wrong resource is refused' => sub { ... };                 # invalid_request
```

- [ ] **Step 2: Run it**: `carton exec prove -l t/controller/oauth-authorize.t`. Expected: FAIL.
- [ ] **Step 3: Implement.** One private `method _authorize_request () -> (\%valid | ($error, $redirect_ok))` shared by GET and POST.
- [ ] **Step 4: Run it.** Expected: PASS.
- [ ] **Step 5: Commit** `Signed-in staff and admins approve or deny a connection on the consent screen`.

### Task 9: Token exchange, refresh rotation and revocation (TIER_2)

**Files:**
- Modify: `lib/Registry/Controller/OAuth.pm` (`token`, `revoke`), `lib/Registry.pm` (routes `POST /oauth/token`, `POST /oauth/revoke`), `t/lib/Test/Registry/Connector.pm`
- Test: `t/controller/oauth-token.t`, `t/controller/oauth-revoke.t`

**Interfaces:**
- Consumes: Task 3's `redeem`, `issue_pair`, `rotate`, `revoke_presented`; Task 8's consent.
- Produces:
  - `POST /oauth/token`, form-encoded. `grant_type=authorization_code` with `code`, `redirect_uri`, `client_id`, `code_verifier` and optional `resource`. `grant_type=refresh_token` with `refresh_token` and `client_id`. Success is 200 JSON from `issue_pair`/`rotate`. Every response sends `Cache-Control: no-store` and `Pragma: no-cache`. An unknown `client_id` is 401 `invalid_client`. A `Refused` is 400 `{ error, error_description }`. Any other `grant_type` is 400 `unsupported_grant_type`.
  - `POST /oauth/revoke` with `token` and `client_id`: 200 with an empty body whether or not the token was known (RFC 7009); an unknown `client_id` is 401 `invalid_client`.
  - Test helpers:
    - `Test::Registry::Connector::connected_client($t, $host, $user) -> { client_id, access_token, refresh_token, redirect_uri }`: registers, signs in with `authenticate_as`, approves and exchanges, all through the real endpoints.
    - `s256($verifier) -> $challenge`.

- [ ] **Step 1: Write the failing tests**

```perl
# t/controller/oauth-token.t
subtest 'a code and its verifier buy a token pair' => sub {
    $t->post_ok( '/oauth/token' => { Host => $h } => form => { grant_type => 'authorization_code', code => $code, redirect_uri => $cb, client_id => $cid, code_verifier => $v } )
      ->status_is(200)->json_like( '/access_token' => qr/^roa_/ )->json_like( '/refresh_token' => qr/^ror_/ )
      ->json_is( '/token_type' => 'Bearer' )->json_is( '/expires_in' => 3600 )->json_is( '/scope' => 'registry:read' )
      ->header_is( 'Cache-Control' => 'no-store' );
};
subtest 'the wrong verifier is invalid_grant' => sub { ... };
subtest 'a redirect_uri that differs by a character is invalid_grant' => sub { ... };
subtest 'a code used twice is refused and the first pair stops working' => sub { ... };
subtest 'a code presented at another tenant\'s host is refused' => sub { ... };      # invalid_client: the client is not registered there
subtest 'refresh rotates: the new pair works, the old access token does not' => sub { ... };
subtest 'a retried refresh within 30 seconds gets a working pair and the connection survives' => sub { ... };   # call 22; the first answer's pair stops working
subtest 'reusing a rotated refresh token is refused and ends the connection' => sub { ... };   # rotated_seconds_ago( $db, $old, 30 ) before the request: time only moves on, so it is 30 s or more when the endpoint reads now()
subtest 'two concurrent refreshes: both are answered and exactly one pair is live' => sub { ... };   # Test::Registry::Fork, as other race tests do; renamed for ruling 6
subtest 'an unsupported grant type is refused' => sub { ... };                       # password, client_credentials
subtest 'the token endpoint needs no CSRF and is limited to the login tier' => sub { ... };

# t/controller/oauth-revoke.t
subtest 'revoking the refresh token ends the grant' => sub { ... };
subtest 'revoking the access token ends the grant' => sub { ... };
subtest 'an unknown token is answered 200 and changes nothing' => sub { ... };
subtest 'another client cannot revoke the token' => sub { ... };
```

- [ ] **Step 2: Run them**: `carton exec prove -l t/controller/oauth-token.t t/controller/oauth-revoke.t`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run them, then `carton exec prove -l t/controller/oauth-*.t t/dao/oauth-*.t`.** Expected: PASS.
- [ ] **Step 5: Commit** `The token endpoint exchanges codes with PKCE and rotates refresh tokens; revocation ends a grant`.

### Task 10: Connected apps at /admin/connections (TIER_2)

**Files:**
- Create: `lib/Registry/Controller/Connections.pm`, `templates/admin/connections/index.html.ep`
- Modify: `lib/Registry.pm` (in the `$admin` group, `:1084-1128`: `GET /admin/connections` → `connections#index`, name `admin_connections`; `POST /admin/connections/:grant_id/revoke` → `connections#revoke`, name `admin_connections_revoke`)
- Test: `t/controller/admin-connections.t`

**Interfaces:**
- Consumes: `OAuthToken->grants_for_user`, `revoke_grant`, `connector_origin`.
- Produces:
  - The page lists only the signed-in person's grants: client name (escaped, marked unverified), access (`Read-only`), connected and last used dates, and a Disconnect button in a form.
  - Above the list, the help text: `To connect Claude, add a custom connector in claude.ai with this URL:` followed by `<code><%= connector_origin %>/mcp</code>`.
  - Revoke flashes `<name> is disconnected.` and redirects to `admin_connections`. A grant that is not the person's flashes `That connection was not found.` and revokes nothing.
  - Uses `admin-header`, `admin-table`, `btn btn-secondary`, `alert` classes as `templates/admin/people/index.html.ep` does.

- [ ] **Step 1: Write the failing test**

```perl
subtest 'staff and admins see their own connections and the connector URL' => sub {
    as( $p->{staff} )->get_ok( '/admin/connections' => { Host => $h } )->status_is(200)->text_is( 'code' => 'http://sacp.localhost/mcp' )->content_like(qr/Claude/);
};
subtest 'another person\'s connection is not listed' => sub { ... };
subtest 'disconnect revokes the grant: its token is refused at /mcp' => sub { ... };   # checked again in Task 11 once /mcp exists; here through OAuthToken->authenticate
subtest 'a person cannot disconnect someone else\'s grant' => sub { ... };
subtest 'parents are refused the screen' => sub { ...->status_is(403) };
```

- [ ] **Step 2: Run it**: `carton exec prove -l t/controller/admin-connections.t`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run it, then `make test`.** Expected: PASS.
- [ ] **Step 5: Commit** `Staff and admins see and disconnect their connected apps`.

---

## PR 3 — Step C1.3: The MCP endpoint and read tools

### Task 11: The MCP endpoint, the bearer path, and tenant_overview (TIER_2)

**Files:**
- Create: `lib/Registry/MCP.pm`, `lib/Registry/MCP/Tools.pm`
- Modify: `lib/Registry.pm`:
  - the bearer path (`:498-542`) per call 3; `$user_to_stash` (`:460-473`) gains `oauth_token`;
  - route `any '/mcp'` → `Registry::MCP->action`, before the catch-all;
  - the protected-resource route now uses `Registry::MCP->server->oauth_metadata`.
- Modify: `t/lib/Test/Registry/Connector.pm` (`mcp`).
- Test: `t/controller/mcp-endpoint.t`

**Interfaces:**
- Consumes: `OAuthToken->authenticate`, `Tenant->can_see_finances`, `connector_origin`, `AdminDashboard->get_overview_stats` (`lib/Registry/DAO/AdminDashboard.pm:100-131`).
- Produces:
  - `Registry::MCP->server -> MCP::Server`: one per process (`state`), `name => 'Registry'`, tools registered by `Registry::MCP::Tools->register($server)`. A `tools` event removes `@Registry::MCP::Tools::MONEY` unless `$context->controller->stash('mcp.finances')`.
  - `Registry::MCP->action -> CODE`: per request, `MCP::Server::Transport::HTTP->new(server => $server, auth => \&auth, metadata_url => $c->connector_origin . '/.well-known/oauth-protected-resource', origins => \&allowed_origin)->handle_request($c)`. It never sets `streaming`.
  - `Registry::MCP::auth($c) -> { principal => $user_id, scopes => [...] }|undef`. It is undef unless `current_user` has `oauth_token`, and undef unless `role` is `admin` or `staff`. On success it stashes `mcp.finances => Tenant->can_see_finances(...)` and `mcp.client_id`.
  - `Registry::MCP::allowed_origin($c, $origin) -> bool` (call 18).
  - `Registry::MCP::Tools`:
    - `our @MONEY = qw(revenue_summary booked_revenue outstanding_instalments)`.
    - `register($class, $server)`; every tool has `scopes => ['registry:read']` and `annotations => { readOnlyHint => true, destructiveHint => false, idempotentHint => true, openWorldHint => false }`.
    - A private `tool(%def)` wraps each `code`. It resolves `$c`, `$db = $c->dao->db`, `$user` and `$finances`, times the call, and writes call 19's log line.
  - Tool `tenant_overview` (no arguments) → `{ active_enrollments, active_programs, waitlist_entries, todays_events, pending_requests, monthly_revenue? }`, `monthly_revenue` only with finances.
  - `Test::Registry::Connector::mcp($t, $host, $token, $method, $params = {}) -> $json`: one current-revision JSON-RPC request with the `MCP-Protocol-Version`, `Mcp-Method` and `Mcp-Name` headers and the `_meta` the SDK requires. `MCP::Client` is used directly where a test needs no Host header.

- [ ] **Step 1: Write the failing test**

```perl
subtest 'no token: 401 pointing at the canonical protected-resource document' => sub {
    $t->post_ok( '/mcp' => { Host => $h } => json => {} )->status_is(401)
      ->header_like( 'WWW-Authenticate' => qr/^Bearer resource_metadata="http:\/\/sacp\.localhost\/\.well-known\/oauth-protected-resource"/ );
};
subtest 'on a non-canonical host the 401 points at the canonical host' => sub { ... };
subtest 'a bad, expired or revoked token gets the same 401 challenge' => sub { ... };
subtest 'an API key is not accepted at /mcp' => sub { ... };                       # rk_ key -> 401
subtest 'an OAuth token is refused anywhere but /mcp' => sub {
    $t->get_ok( '/admin/dashboard' => { Host => $h, Authorization => "Bearer $at" } )->status_is(401);
};
subtest 'tools/list: every tool is read-only, scoped and private' => sub {
    my $r = mcp( $t, $h, $admin_at, 'tools/list' );
    ok $_->{annotations}{readOnlyHint}, $_->{name} for $r->{result}{tools}->@*;
    is $r->{result}{cacheScope}, 'private';
};
subtest 'plain staff are not offered the money tools' => sub {
    is_deeply [ sort map { $_->{name} } $staff_list->@* ], [ sort @shared ];
    like mcp( $t, $h, $staff_at, 'tools/call', { name => 'revenue_summary', arguments => \%a } )->{error}{message}, qr/not found/;
};
subtest 'tenant_overview matches the dashboard, with money only for finances' => sub {
    is_deeply structured( $admin_call ), AdminDashboard->get_overview_stats($db);
    ok !exists structured( $staff_call )->{monthly_revenue};
};
subtest 'a token works on every host of its tenant and on no other' => sub {
    ok_call( $h ); ok_call( 'studio.example' );                       # after a verified custom domain is added
    is_401( 'other.localhost' ); is_401( 'unknown-host.example' );    # another tenant; the registry fallback
};
subtest 'X-As-Tenant and as-tenant are ignored on /mcp' => sub { ... };
subtest 'deactivating the person or changing their role to parent ends access on the next call' => sub { ... };
subtest 'revoking finances drops the money tools on the next call' => sub { ... };
subtest 'disconnecting on /admin/connections ends access on the next call' => sub { ... };
subtest 'a foreign Origin is refused, claude.ai is allowed' => sub { ... };          # 403 / 200
subtest 'a failing tool answers Internal error and logs it, with no SQL or trace in the body' => sub { ... };   # the test file registers its own tool on the real server whose code dies with "SELECT secret ..."
subtest 'each call is logged without arguments or the token' => sub { ... };          # capture app log
```

- [ ] **Step 2: Run it**: `carton exec prove -l t/controller/mcp-endpoint.t`. Expected: FAIL.
- [ ] **Step 3: Implement.** In the bearer path: on `^ro[acr]_`, call `OAuthToken->authenticate($dao->db, $token, $tenant->id)` only when the path is `/mcp`. On success, find the user and run `$user_to_stash->($user, oauth_token => $tok)` and `$stash_user`. On failure, return without rendering. On any other path, render 401 `{ error => 'This token is only accepted at /mcp' }`.
- [ ] **Step 4: Run it, then `carton exec prove -l t/controller/ t/security/`.** Expected: PASS.
- [ ] **Step 5: Commit** `POST /mcp serves read tools as the token's person in the host's tenant`.

### Task 11b: Authenticated requests get their own, higher rate limit (TIER_2)

**Files:**
- Modify: `lib/Registry/Middleware/RateLimit.pm` (new `$AUTHENTICATED_LIMIT = 300`, `$BAD_CREDENTIAL_LIMIT = 100`; `limited` defers credential-bearing requests; new `limited_after_auth`), `lib/Registry.pm` (a `before_dispatch` registered with the limiter, `:969-979`, so it runs after the auth hook at `:486`; the bearer path and session auth stash `rate_limit.person` and `rate_limit.bad_credential`), `lib/Registry/DAO/OAuthToken.pm` (`owner_of`)
- Test: `t/unit/rate-limit-authenticated.t`

**Interfaces:**
- Consumes: Task 11's bearer path; `ApiKey->find_by_plaintext` (returns expired keys too); Task 3's token table.
- Produces:
  - `OAuthToken->owner_of($db, $plaintext) -> $user_id|undef`: the person behind any token row with that hash, whatever its state. Used only for counting; it authenticates nothing.
  - `RateLimit->limited($c)`: for a path in `@AUTH_PATHS`, per IP at `$AUTH_LIMIT` as today. Otherwise, a request carrying `Authorization: Bearer` or a session `user_id` is not counted here; it is refused 429 only when `badcred:<ip>` is already over `$BAD_CREDENTIAL_LIMIT` (checked without incrementing). Anything else is per IP at `$GENERAL_LIMIT` as today.
  - `RateLimit->limited_after_auth($c)`: does nothing for requests `limited` already counted. If the stash has `rate_limit.person`, counts `person:<tenant>:<id>` at `$AUTHENTICATED_LIMIT`. If the stash has `rate_limit.bad_credential`, counts `badcred:<ip>` at `$BAD_CREDENTIAL_LIMIT`. Otherwise (a session cookie naming no live user), counts the IP at `$GENERAL_LIMIT`. A request already rendered (a 401 from the bearer path) is still counted, and nothing is rendered over it.
  - The bearer path stashes `rate_limit.person` for a valid credential and for a known but unusable one (`ApiKey` found but expired; `OAuthToken->owner_of` defined), and `rate_limit.bad_credential => 1` for an unknown one. Session auth stashes `rate_limit.person` when it stashes `current_user`.

- [ ] **Step 1: Write the failing test** (each subtest sets `local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 0` and a fresh app)

```perl
# t/unit/rate-limit-authenticated.t
subtest 'a token holder keeps going past the per-IP limit' => sub {
    mcp_ok( $t, $h, $at ) for 1 .. $GENERAL_LIMIT + 20;              # one IP, all 200
};
subtest 'two people behind one address have separate budgets' => sub {
    mcp_ok( $t, $h, $admin_at ) for 1 .. $AUTHENTICATED_LIMIT;
    mcp_ok( $t, $h, $staff_at );                                     # still 200
    $t->post_ok( '/mcp' => { Host => $h, Authorization => "Bearer $admin_at" } => json => $list )->status_is(429)->header_exists('Retry-After');
};
subtest 'a signed-in browser session is counted against its person' => sub {
    authenticate_as( $t, $admin ); $t->get_ok('/admin/dashboard')->status_is(200) for 1 .. $GENERAL_LIMIT + 20;
};
subtest 'an expired or revoked token counts against its person, not the address' => sub {
    $t->post_ok( '/mcp' => { Host => $h, Authorization => "Bearer $revoked" } => json => $list )->status_is(401) for 1 .. $BAD_CREDENTIAL_LIMIT + 5;
    mcp_ok( $t, $h, $other_at );                                      # same IP, another person: 200
};
subtest 'unknown tokens are counted per address and then refused before lookup' => sub {
    $t->post_ok( '/mcp' => { Host => $h, Authorization => 'Bearer roa_' . 'x' x 43 } => json => $list )->status_is(401) for 1 .. $BAD_CREDENTIAL_LIMIT;
    $t->post_ok( '/mcp' => { Host => $h, Authorization => "Bearer $at" } => json => $list )->status_is(429);   # even a good token, from that address, this window
};
subtest 'credential-issuing paths stay at 10 a minute per address, signed in or not' => sub {
    authenticate_as( $t, $admin ); token_request() for 1 .. 10; token_request_is(429);
};
subtest 'anonymous requests keep the per-address limit' => sub { ... };   # $GENERAL_LIMIT + 1 -> 429
```

- [ ] **Step 2: Run it**: `carton exec prove -l t/unit/rate-limit-authenticated.t`. Expected: FAIL.
- [ ] **Step 3: Implement** as the Interfaces say. Update the limiter's ABOUTME and the comment at `lib/Registry.pm:969-973`: authenticated requests now pass the auth hook before they are counted. `_request_key` stays the one source of the address, so the limiter and the signup caps (call 21) keep keying on the same `$c->tx->remote_address`.
- [ ] **Step 4: Run it, then `carton exec prove -l t/unit/rate-limit*.t t/security/provisioning-rate-limit.t t/dao/signup-daily-limit.t t/controller/signup-waitlist-first-page.t t/controller/ t/security/`.** Expected: PASS, with the signup caps unchanged.
- [ ] **Step 5: Commit** `Authenticated requests are rate-limited per person, not per address`.

### Task 11c: Every MCP tool call is a metered use, unpriced (TIER_1)

It records uses only. It does not change `due_for_stripe`, `ReportMeterEvents` or any Stripe call, so it is TIER_1; its tests prove the Stripe path never sees these uses.

**Files:**
- Create: `sql/deploy/connector-tool-calls-meter.sql` (+revert, +verify)
- Modify: `lib/Registry/MCP/Tools.pm` (the private `tool` wrapper), `sql/sqitch.plan` (`connector-tool-calls-meter [users-finances]`, at the end), `sql/test-schema.sql`, `t/database/revert-round-trip.t` (`connector-tool-calls-meter` appended, one slug added)
- Test: `t/dao/metering-connector-tool-calls.t`, `t/controller/mcp-metering.t`

**Interfaces:**
- Consumes: `Registry::DAO::MeteringEvent->record($db, { meter_key, resource, source_kind, source_id, labels })` (`lib/Registry/DAO/MeteringEvent.pm:43`), as `WorkflowRun->create` and `Notification->send_email` call it; `MeteringEvent->due_for_stripe`, `needing_alert`, `usage_by_tenant`; `Test::Registry::Metering::events_for`; Task 11's `tool` wrapper.
- Schema (`connector-tool-calls-meter`):
  - In `registry` and every tenant schema that has `metering_events` (the loop `metering-events.sql` uses), the `meter_key` CHECK gains `'connector_tool_calls'` and the `source_kind` CHECK gains `'mcp_tool_call'` (drop and re-add `metering_events_meter_key_check` and `metering_events_source_kind_check`).
  - `offer_version_meters`' `meter_key` CHECK is not changed, so no offer version can carry a price for this meter. That is what keeps it unpriced.
  - One registry resource: `INSERT INTO registry.resources (id, name, kind) VALUES (md5('connector-tool-calls-meter/claude-connector')::uuid, 'claude connector', 'unbounded')`, as `metering-events.sql` seeds `new studio signup`. No offer or entitlement grants it, so each use is stored with `reason = 'no_entitlement'`, which keeps it out of `due_for_stripe` and `needing_alert`.
  - The revert deletes `metering_events` rows with that meter key, then the resource, then restores both CHECKs. It discards the recorded calls, as reverting any meter would.
- Produces:
  - After a tool's `code` returns a result that is not an error, the wrapper calls `MeteringEvent->record( $c->dao->db, { meter_key => 'connector_tool_calls', resource => 'claude connector', source_kind => 'mcp_tool_call', source_id => $call_id, labels => { tool => $name } } )`. The holder is the host's tenant, read from `current_schema()` by `record`.
  - `$call_id` is a v4 uuid from `Crypt::URandom::urandom(16)`, made once per `tools/call` and stashed as `mcp.call_id`, before the tool runs. A second `record` for the same call is a no-op through `metering_events_source_key (source_kind, source_id)` and `ON CONFLICT DO NOTHING`, the idempotency every meter uses. A client that sends the request again makes a new call, which is recorded again, just as reloading a page starts a new workflow run.
  - A refusal (`text_result(..., 1)`), an exception, an unknown or hidden tool, and any request the bearer path or `auth` turned away record nothing. If `record` itself dies, the call answers the SDK's `Internal error` and is logged, as any tool failure is.
  - `tools/list` and other methods record nothing.
  - Call 19's log line is unchanged.

- [ ] **Step 1: Write the failing tests**

```perl
# t/dao/metering-connector-tool-calls.t
subtest 'the meter and its resource exist in registry and in every tenant schema' => sub { ... };   # a tenant provisioned after the change accepts the CHECK values
subtest 'recording the same call twice keeps one use' => sub {
    MeteringEvent->record( $db, \%call ) for 1, 2;
    is scalar events_for( $db, source_kind => 'mcp_tool_call', source_id => $call{source_id} )->@*, 1;
};
subtest 'no offer version can price the meter' => sub {
    throws_ok { insert_offer_version_meter( meter_key => 'connector_tool_calls', unit_price_cents => 1 ) } qr/check/;
};
subtest 'a tool-call use is never due for Stripe and never alerts' => sub {
    # holder on Solo v5 with a Stripe customer and subscription id set through their DAO setters
    ok !grep { $_->{meter_key} eq 'connector_tool_calls' } MeteringEvent->due_for_stripe($db)->@*;
    ok !grep { $_->{meter_key} eq 'connector_tool_calls' } MeteringEvent->needing_alert($db)->@*;   # occurred_at 31 days ago
};
subtest 'the report job posts nothing for it' => sub { ... };   # Registry::Job::ReportMeterEvents run with local *Registry::Service::Stripe::*_async counting posts: none names it
subtest 'usage_by_tenant lists it with nothing waiting' => sub { ... };

# t/controller/mcp-metering.t
subtest 'a tool call records exactly one use, labelled with the tool' => sub {
    mcp( $t, $h, $at, 'tools/call', { name => 'tenant_overview', arguments => {} } );
    my @e = events_for( $db, meter_key => 'connector_tool_calls' )->@*;
    is scalar @e, 1; is $e[0]{labels}{tool}, 'tenant_overview'; is $e[0]{holder_tenant_id}, $tenant->id;
};
subtest 'a bad token or another tenant\'s token records none' => sub { ... };          # 401s at h and at other.localhost
subtest 'a refused or failing call records none' => sub { ... };                       # revenue_summary with from after to; a money tool for plain staff (not found)
subtest 'tools/list records none' => sub { ... };
subtest 'a request sent twice is two calls, each recorded once' => sub { ... };         # two uses, two distinct source_ids
```

- [ ] **Step 2: Run them**: `carton exec prove -l t/dao/metering-connector-tool-calls.t t/controller/mcp-metering.t`. Expected: FAIL.
- [ ] **Step 3: Write the migration; record in the wrapper.**
- [ ] **Step 4: Run them, then `carton exec prove -l t/dao/metering-*.t t/job/report-meter-events.t t/priceops/metering.t t/controller/platform-usage.t t/database/ t/controller/mcp-*.t`.** Expected: PASS.
- [ ] **Step 5: `make test-schema`; commit** `Every MCP tool call is recorded on an unpriced connector_tool_calls meter`.

### Task 12: One revenue ledger by period, and revenue_summary (TIER_2)

**Files:**
- Modify: `lib/Registry/DAO/AdminDashboard.pm` (`monthly_revenue`, `:76-97`, rewritten on the new method), `lib/Registry/MCP/Tools.pm`
- Test: `t/dao/revenue-by-period.t`, `t/controller/mcp-revenue-summary.t`

**Interfaces:**
- Produces:
  - `AdminDashboard->revenue_by_period($db, period => 'day'|'week'|'month', from => 'YYYY-MM-DD', to => 'YYYY-MM-DD') -> [ { period_start => 'YYYY-MM-DD', collected => [money], refunded => [money], net => [money] } ]`, ordered by `period_start`. Or call it with `current => 1` in place of `from`/`to`: the period containing now. Each movement buckets by `date_trunc($period, settled_at AT TIME ZONE z.time_zone)`, the same join and zone `monthly_revenue` uses today. Weeks start Monday. `from`/`to` are inclusive local dates. A period with no movement is absent.
  - `monthly_revenue($db)` becomes the per-currency sum of `net` over `revenue_by_period(period => 'month', current => 1)` (call 14). Its signature and output shape are unchanged.
  - Tool `revenue_summary { period: enum[day,week,month], from: date, to: date }` (required: `from`, `to`; dates are checked with a `pattern` of `^\d{4}-\d{2}-\d{2}$`, not `format`, which draft 2020-12 treats as an annotation only). It returns `{ period, from, to, periods => [...] }`. It refuses `from` after `to` or a range over 731 days with `text_result(..., 1)`. Its description says this is money collected and refunded, not owed or possible.

- [ ] **Step 1: Write the failing tests**

```perl
# t/dao/revenue-by-period.t  (seeded with Test::Registry::AdminData: paid_booking, refund_of, instalment_row)
subtest 'collected, refunded and net by month, per currency' => sub { ... };
subtest 'a refund counts in the month it was recorded, not the month paid' => sub { ... };
subtest 'a payment at 23:30 local on the last day buckets in that month, as the dashboard does' => sub { ... };   # America/Chicago location, settled_at = 05:30 UTC next day
subtest 'day and week periods' => sub { ... };
subtest 'currencies are never added together' => sub { ... };
subtest 'monthly_revenue is the current month of revenue_by_period' => sub {
    is_deeply AdminDashboard->monthly_revenue($db), net_sum( AdminDashboard->revenue_by_period( $db, period => 'month', current => 1 ) );
};

# t/controller/mcp-revenue-summary.t
subtest 'revenue_summary\'s current month agrees with the dashboard' => sub {
    is_deeply this_month_net( tool( revenue_summary => { period => 'month', from => $first, to => $today } ) ), AdminDashboard->get_overview_stats($db)->{monthly_revenue};
};
subtest 'a reversed or over-long range is a tool error with a sentence' => sub { ... };
subtest 'a malformed date is refused by the schema' => sub { ... };           # Invalid arguments
subtest 'staff with finances may call it, plain staff may not' => sub { ... };
```

- [ ] **Step 2: Run them**: `carton exec prove -l t/dao/revenue-by-period.t t/controller/mcp-revenue-summary.t`. Expected: FAIL.
- [ ] **Step 3: Implement.** Keep `$MONEY` and `first_event` as they are; the new method's SQL wraps them.
- [ ] **Step 4: Run them, then `carton exec prove -l t/dao/admin-dashboard*.t t/controller/admin-dashboard*.t t/robustness/admin-data-accuracy.t`.** Expected: PASS, with no dashboard figure changed.
- [ ] **Step 5: Commit** `Revenue by day, week or month from the dashboard's own ledger; the dashboard's month is its current period`.

### Task 13: Owed money: outstanding_instalments and booked_revenue (TIER_2)

**Files:**
- Modify: `lib/Registry/DAO/AdminDashboard.pm`, `lib/Registry/MCP/Tools.pm`
- Test: `t/dao/owed-instalment-totals.t`, `t/controller/mcp-owed-money.t`

**Interfaces:**
- Produces:
  - `AdminDashboard->owed_instalment_totals($db) -> [ { program_id, program_name, due_month => 'YYYY-MM', currency, cents, count, past_due_cents, past_due_count } ]`. It covers the rows `outstanding_instalments` covers (`:242`), with past due as defined there (`:236`). The program is the project of the entitlement's first event. Rows with no event are grouped under `program_id => undef, program_name => 'Unscheduled'`. It selects no name, email or child column.
  - Tool `outstanding_instalments` (no arguments) → `{ by_due_month => [ { due_month, owed => [money], count, past_due => [money], past_due_count } ] }`.
  - Tool `booked_revenue` (no arguments) → `{ by_program => [ { program_id, program_name, by_due_month => [ { due_month, owed => [money], count } ], owed => [money] } ] }`. Its description says this is money owed but not yet collected, never overlapping `revenue_summary`, and that `capacity_and_pricing`'s potential is not booked.

- [ ] **Step 1: Write the failing tests**

```perl
# t/dao/owed-instalment-totals.t  (instalment_row: pending future, pending past due date, failed, completed, cancelled)
subtest 'pending and failed instalments are owed; completed and cancelled are not' => sub { ... };
subtest 'past due is failed or due before today at the booking\'s location' => sub { ... };
subtest 'totals agree with the rows outstanding_instalments lists' => sub {
    is sum( map { $_->{cents} } owed() ), sum( map { $_->{amount_cents} } AdminDashboard->outstanding_instalments( $db, limit => 1e6 )->@* );
};
subtest 'no payer or child names are selected' => sub { ok !grep { /name|email/ && !/program_name/ } map { keys %$_ } owed() };

# t/controller/mcp-owed-money.t
subtest 'outstanding_instalments totals by due month and currency, with counts' => sub { ... };
subtest 'booked_revenue groups the same money by program and due month' => sub { ... };
subtest 'neither tool is offered to plain staff' => sub { ... };
```

- [ ] **Step 2: Run them**: `carton exec prove -l t/dao/owed-instalment-totals.t t/controller/mcp-owed-money.t`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run them.** Expected: PASS.
- [ ] **Step 5: Commit** `Owed instalments totalled by due month and by program, with no names`.

### Task 14: capacity_and_pricing (TIER_2)

**Files:**
- Modify: `lib/Registry/DAO/AdminDashboard.pm`, `lib/Registry/MCP/Tools.pm`
- Test: `t/dao/capacity-and-pricing.t`, `t/controller/mcp-capacity-and-pricing.t`

**Interfaces:**
- Consumes:
  - `Resource->free_units`/`committed_units` (`lib/Registry/DAO/Resource.pm:291-315`);
  - `Resource->on_sale` (`:246`);
  - `OfferVersion->choosable_for($db, $resource_id, $ctx)` with `$ctx = { at }` (`lib/Registry/DAO/OfferVersion.pm:456`);
  - `$version->could_be_chosen($db, $at)` (`:445`).
- Produces:
  - `AdminDashboard->capacity_and_pricing($db, through => 'YYYY-MM-DD') -> [ { program_id, program_name, resource_id, name, kind => 'session'|'class', first_day, capacity, open_seats, prices => [ { offer_name, offer_version_id, currency, price_cents, conditional => 0|1, conditions => [kinds], potential_cents } ] } ]`.
    - It covers on-sale session resources and in-studio occurrence resources whose first day falls between today and `through` (local dates).
    - `open_seats` is `capacity - committed_units`, not `free_for_public`, so a seat owed to an offered child is taken and a seat a waiting child may get is still possible.
    - `potential_cents` is `open_seats * price_cents`.
    - A version is listed when `could_be_chosen` at now. `conditional` is 1 when it has any condition.
  - Tool `capacity_and_pricing { through?: date }` (default today plus 90 days, at most 366). Without finances each row keeps `open_seats` and `capacity` and has no `prices`. Its description says potentials are possible money, not a projection, and conditional prices (sibling, early-bird) apply only to some buyers.

- [ ] **Step 1: Write the failing tests**

```perl
subtest 'open seats are capacity less committed seats' => sub { ... };          # a booked seat, a live hold and an offered waitlist seat each count
subtest 'each choosable version has a price and a potential' => sub { ... };
subtest 'sibling and early-bird versions are labelled conditional' => sub { ... };
subtest 'an early-bird whose deadline passed is not listed' => sub { ... };
subtest 'in-studio class occurrences are included as classes' => sub { ... };
subtest 'past and unpublished sessions are not' => sub { ... };
subtest 'plain staff get seats without prices or potentials' => sub { ... };   # tool test
subtest 'a through date over a year ahead is a tool error' => sub { ... };
```

- [ ] **Step 2: Run them**: `carton exec prove -l t/dao/capacity-and-pricing.t t/controller/mcp-capacity-and-pricing.t`. Expected: FAIL.
- [ ] **Step 3: Implement.** Add a private `_occurrences($db)` next to `_sessions` (`:136-161`) for occurrence resources (`resources.event_id`). Do the per-resource seat and version calls in Perl over the listed resources, as `ProgramListing` does (`lib/Registry/DAO/WorkflowSteps/ProgramListing.pm:60-110`).
- [ ] **Step 4: Run them.** Expected: PASS.
- [ ] **Step 5: Commit** `Open seats, prices and what they could bring in, with conditional prices labelled`.

### Task 15: list_programs and get_program (TIER_1)

**Files:**
- Modify: `lib/Registry/DAO/AdminDashboard.pm`, `lib/Registry/MCP/Tools.pm`
- Test: `t/controller/mcp-programs.t`

**Interfaces:**
- Consumes: `program_overview($db, $range, finances => $bool)` (`:186-218`, Task 5's option), Task 14's `_occurrences`, `WaitlistEntry->queued_count` (`lib/Registry/DAO/WaitlistEntry.pm:158`), `Offer->versions`.
- Produces:
  - `AdminDashboard->class_overview($db, $range) -> [ { program_id, program_name, program_status, occurrence_count, total_capacity, filled, waitlist_count, earliest_start, latest_start } ]`: in-studio classes, grouped by project, with the same `current|upcoming|all` meaning as `program_overview`.
  - `AdminDashboard->program_detail($db, $project_id) -> HASH|undef`: `{ program_id, name, status, sessions => [ { resource_id, name, first_day, last_day, days => ['YYYY-MM-DD'], capacity, filled, waitlist } ], occurrences => [ { resource_id, local_start, time_zone, capacity, filled, waitlist } ], offers => [ { offer_id, name, versions => [ { offer_version_id, version, currency, price_cents, conditions => [kinds] } ] } ] }`. `filled` is `committed_units`; `waitlist` is `queued_count`. Offers are published, unsuperseded versions buying any of its resources.
  - Tool `list_programs { range?: enum[current,upcoming,all] }` (default `upcoming`) → `{ programs => program_overview( $db, $range, finances => $finances ), classes => [...class_overview...] }`. A session row's `revenue` and a program's `revenue` are money fields (call 12), dropped by the same option the screen uses, so the screen and the tool cannot disagree.
  - Tool `get_program { program_id: uuid }` → `program_detail`. An unknown id gives the tool error `No program with that id in this studio.`

- [ ] **Step 1: Write the failing test**

```perl
subtest 'list_programs agrees with the dashboard\'s program overview' => sub { ... };
subtest 'in-studio classes are listed with their occurrences\' capacity and fill' => sub { ... };
subtest 'plain staff get no revenue fields' => sub { ... };
subtest 'get_program returns sessions, days, capacity, filled seats, waitlist and published offers' => sub { ... };
subtest 'get_program with another tenant\'s program id finds nothing' => sub { ... };
subtest 'get_program with a non-uuid is refused by the schema' => sub { ... };
```

- [ ] **Step 2: Run it**: `carton exec prove -l t/controller/mcp-programs.t`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run it, then `carton exec prove -l t/dao/admin-dashboard*.t t/dao/program-overview-sessions.t`.** Expected: PASS.
- [ ] **Step 5: Commit** `Claude lists programs and classes and reads one in detail`.

### Task 16: enrollment_trends, waitlists and upcoming_events (TIER_1)

**Files:**
- Modify: `lib/Registry/DAO/AdminDashboard.pm` (`get_waitlist_summary`, `:296-311`), `lib/Registry/DAO/Event.pm` (`get_events_for_date`, `:270`), `lib/Registry/MCP/Tools.pm`
- Test: `t/controller/mcp-activity.t`

**Interfaces:**
- Produces:
  - `AdminDashboard->waitlist_counts($db) -> [ { program_name, resource_id, session_name, waiting, offered, expiring_soon } ]`, every queued resource ordered by total desc. It counts children's entries only (`family_member_id IS NOT NULL`, as `WaitlistEntry->resources_waiting` does since #530): a studio-signup waitlist entry, held by a name and email with no family member, is never counted or read. `get_waitlist_summary` becomes its first 10 rows with its existing keys (`total_waiting = waiting + offered`, `offers_pending = offered`), so both read one query.
  - `Event->in_range($db, $from, $to) -> [ { event_id, local_date, local_start, local_end, time_zone, event_name, session_name, program_name, location_name, capacity, filled } ]` (inclusive local dates, each event in its own zone). `get_events_for_date($db, $date)` keeps its output and shares the SELECT, with `filled` being `$ENROLLED_COUNT` (`:108`).
  - Tool `enrollment_trends { period: enum[week,month,quarter] }` → `get_enrollment_trends` (`:315-343`) unchanged.
  - Tool `waitlists` (no arguments) → `{ waitlists => waitlist_counts }`.
  - Tool `upcoming_events { from: date, to: date }`, at most 92 days → `{ events => in_range }`.

- [ ] **Step 1: Write the failing test**

```perl
subtest 'enrollment_trends matches the dashboard chart' => sub { ... };
subtest 'waitlists counts waiting and offered children by session, with no names' => sub { ... };
subtest 'studio-signup waitlist entries are not counted' => sub { ... };   # a signup entry on registry's new studio signup resource: waitlist_counts on registry's schema leaves it out
subtest 'the dashboard waitlist summary is unchanged' => sub { ... };
subtest 'upcoming_events lists events in range with filled seats against capacity, in local dates' => sub { ... };
subtest 'an over-long event range is a tool error' => sub { ... };
```

- [ ] **Step 2: Run it**: `carton exec prove -l t/controller/mcp-activity.t`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run it, then `carton exec prove -l t/dao/admin-dashboard*.t t/controller/admin-dashboard*.t t/priceops/after-school-and-camp.t t/dao/signup-waitlist.t`.** Expected: PASS.
- [ ] **Step 5: Commit** `Claude reads enrolment trends, waitlist counts and upcoming events`.

### Task 17: Isolation and data minimization across every tool (TIER_2)

**Files:**
- Test: `t/security/connector-isolation.t`, `t/security/connector-data-minimization.t`

**Interfaces:**
- Consumes: every tool in `Registry::MCP->server->tools`, `connector_tenant`, `connected_client`, `mcp`, and `Test::Registry::AdminData` for a seed with distinctive names (child `Zephyrine Quillfeather`, born `2018-03-14`, parent email `quill.parent@example.test`, emergency contact `Ottoline Brack`, a medical note).

- [ ] **Step 1: Write the tests.** Both iterate over the server's own tool list, so a tool added later is covered without editing them.

```perl
# t/security/connector-data-minimization.t
for my $tool ( map { $_->name } Registry::MCP->server->tools->@* ) {
    subtest "$tool returns no family member's personal data" => sub {
        my $body = encode_json( call_with_valid_args( $tool ) );
        unlike $body, qr/\Q$_\E/i for 'Zephyrine', 'Quillfeather', '2018-03-14', 'quill.parent@example.test', 'Ottoline', $medical_note;
    };
}

# t/security/connector-isolation.t
for my $tool (...) {
    subtest "$tool at tenant B never shows tenant A's data" => sub { ... };   # tenant A seeded with a program 'Only In A', B empty
}
subtest 'a token from tenant A is refused at tenant B and at B\'s custom domain' => sub { ... };
subtest 'X-As-Tenant naming A, with B\'s token at B, still reads B' => sub { ... };
subtest 'no tool takes a tenant argument' => sub {
    for my $tool ( Registry::MCP->server->tools->@* ) {
        my $props = $tool->input_schema->{properties} // {};
        ok !( grep { /tenant|slug|schema/ } keys %$props ), $tool->name;
    }
};
subtest 'plain staff see no money field in any shared tool' => sub { ... };   # walks keys for /revenue|cents|price|potential/
```

- [ ] **Step 2: Run them**: `carton exec prove -l t/security/connector-*.t`. Expected: PASS if Tasks 11 to 16 hold the lines. A failure is a defect in the tool it names, fixed in this task.
- [ ] **Step 3: Run `make test`.** Expected: PASS.
- [ ] **Step 4: Commit** `Every connector tool stays in its tenant and returns no family member's personal data`.

---

## PR 4 — Step C1.4: Acceptance

### Task 18: The whole flow as claude.ai walks it (TIER_2)

**Files:**
- Test: `t/e2e/claude-connector.t`

**Interfaces:** Consumes everything above through HTTP only. It reads no DAO, except the magic link URL, which it takes from the notification `request_magic_link` wrote (as `t/dao/email-templates-auth.t` reads it). It sets `REGISTRY_BASE_DOMAINS=localhost`. Each discovered URL is followed by its path, with its host as the `Host` header, so the test never resolves DNS.

- [ ] **Step 1: Write the test.** Its subtests, in order:
  1. `an unauthenticated MCP request gets 401 with resource_metadata`: `POST /mcp` with a legacy `initialize` body → 401, and the metadata URL is parsed from `WWW-Authenticate`.
  2. `protected-resource metadata names the authorization server`, then `authorization-server metadata offers S256, registration and revocation`: each URL comes from the document before it.
  3. `dynamic registration returns a public client`: claude.ai's shape, `redirect_uris => ['https://claude.ai/api/mcp/auth_callback']`.
  4. `authorize sends Jordan to login with return_to`, `she signs in by magic link and lands back on authorize`, `consent shows Registry's tenant and her name`, `she approves and the redirect carries a code and the state`. The link is requested in one browser and opened in another, as her phone would.
  5. `the code and the PKCE verifier buy a token pair`.
  6. `initialize, tools/list and tools/call as a 2025-11-25 client`: the legacy handshake as claude.ai speaks it today, with no `_meta` and `MCP-Protocol-Version: 2025-11-25` after `initialize`. `tools/list` shows ten tools for her. `tools/call` `tenant_overview` returns the dashboard's numbers. Then `the same calls as a current-revision client`: `server/discover`, `tools/list`, `tools/call` through `MCP::Client`.
  7. `refresh rotates, the old access token stops working and the new one works`.
  8. `revoke ends the connection: /mcp answers 401 and /admin/connections lists nothing`.
- [ ] **Step 2: Run it**: `carton exec prove -l t/e2e/claude-connector.t`. Expected: PASS. A failure is a defect in the task that owns that step, fixed there with its own test first.
- [ ] **Step 3: Run `make test`.** Expected: PASS.
- [ ] **Step 4: Commit** `End to end: discovery, registration, login, consent, PKCE, MCP calls, rotation and revocation`.

### Task 19: perigrin connects Claude Code to a local Registry (TIER_1, manual)

Not a CI test. perigrin runs it and records the result in PR 4's description.

- [ ] **Step 1:** `make reset && make dev-server` with `REGISTRY_BASE_DOMAINS=localhost`. Sign up a test tenant `conn` (or use the SACP seed) and note an admin's email.
- [ ] **Step 2:** `claude mcp add --transport http registry-local http://conn.localhost:3000/mcp`, then `/mcp` in Claude Code and choose to authenticate.
- [ ] **Step 3:** In the browser that opens, sign in with the magic link (development mail goes to the log), check the consent screen (client named as Claude Code gave it, marked unverified; tenant; person; read-only lines), and approve.
- [ ] **Step 4:** Ask Claude Code "what is on this month at my studio, and how much revenue so far?". Expected: it calls `upcoming_events` and `revenue_summary`, and the revenue equals `/admin/dashboard`'s Monthly Revenue.
- [ ] **Step 5:** Disconnect on `/admin/connections`; the next Claude Code tool call fails with an authentication error.
- [ ] **Step 6:** Record pass or fail, the Claude Code version, and the `redirect_uris` it registered. They must name the port Claude Code actually listens on, since redirect URIs match exactly (call 6). If Claude Code registers a different port, or none, stop and ask perigrin; do not loosen the match.

### Task 20: Release gate: claude.ai against a test tenant on production (TIER_2, manual)

Not a CI test. It is the gate for telling studios about the connector. It runs after PR 4 is deployed.

- [ ] **Step 1:** On production, create a test tenant (no real families). Make perigrin its admin. Seed one program with one paid booking through the real checkout in Stripe test mode on the test tenant's connected account, if production allows test mode; otherwise a free program and no revenue assertion.
- [ ] **Step 2:** In claude.ai, Settings, Connectors, add a custom connector with `https://<test-tenant canonical host>/mcp`.
- [ ] **Step 3:** Complete sign-in by magic link and approve. Expected: claude.ai shows the connector connected and lists ten tools.
- [ ] **Step 4:** Ask about upcoming events and (if seeded) this month's revenue. Expected: the answers match `/admin/dashboard`.
- [ ] **Step 5:** Check the logs: one `mcp tool=` line per call, no token or argument values.
- [ ] **Step 6:** Disconnect from `/admin/connections`; claude.ai's next call fails and asks to reconnect.
- [ ] **Step 7:** Record the outcome, the `redirect_uris` and `token_endpoint_auth_method` claude.ai registered, and whether it sent `resource`. If claude.ai needs something this plan refused (a client secret, CORS on more endpoints, Client ID Metadata Documents), that is a new task, not a patch in place.

---

## Self-review

- **Spec coverage.** The endpoints table maps to Tasks 6, 8, 9, 10 and 11. Host and token binding is Tasks 6 and 11. OAuth details are Tasks 2, 3, 8 and 9. Login return-to is Task 7. Token storage is Tasks 2 and 3. The MCP server is Task 11. The ten phase-1 tools are Tasks 11 to 16. Revenue on today's model is Tasks 12 to 14. Data minimization is Tasks 13, 16 and 17. Roles and the dashboard rule are Tasks 4, 5 and 11. Observability is Task 11 (phase-2 audit is out of scope); metering is Task 11c. Testing is every task, plus Tasks 17 to 20. The open risks are Task 1 (pin) and Tasks 18 to 20 (local, then production).
- **Gaps fixed while reviewing.** Moved the bearer dispatch from the plumbing task into Task 11, where `/mcp` exists to test it. Added the path-suffixed protected-resource route. Added the `as-tenant` consent test to Task 8.
- **Type consistency.** `connector_origin`, `can_see_finances($db, $slug, $user_id)`, `grant_id`, `@Registry::MCP::Tools::MONEY` and the `{ currency, cents }` list are named identically in every task that uses them.
- **Proportion.** Signatures, subtest names and pinned values only. No method bodies, except the regular expressions that decide what is accepted.

## Decided with perigrin (2026-12-07)

1. **`finances` lives on each studio's `users` table**, in `registry` and every tenant schema, not on `registry.tenant_users`. A staff member the studio created exists only in the tenant's schema and has no `tenant_users` row (`lib/Registry/DAO/Tenant.pm:337-357`; `role_in` reads their local `user_type`, `:376-383`). Call 13, Task 4.
2. **Passkey sign-in in the browser is a separate change.** The login page's passkey section is hidden and no script calls `/auth/webauthn/auth/begin` or `/complete` (`templates/auth/login.html.ep:19-23`), so sign-in is by magic link in practice. This plan only keeps return-after-sign-in working for passkeys: `webauthn_auth_complete` returns `redirect_to`. Call 9, Task 7.
3. **The spec's order of request checks is corrected** (separate commit on the spec, design unchanged): the rate limit runs first, as an `around_dispatch` hook (`lib/Registry.pm:969-979`), then the `before_dispatch` hooks in order: auth (`:486`), log context (`:577`), CSRF (`:861`), canonical-domain redirect (`:985`). Task 11b adds the per-person count after auth.
4. **Loopback redirect URIs are allowed, in production too:** `http://localhost:<port>` and `http://127.0.0.1:<port>` (RFC 8252, any port), next to `https`. Call 6, Task 2.
5. **Task 5 also hides per-program and per-session revenue on the dashboard** (`templates/admin-dashboard/program_overview.html.ep:58,70`) **and `paid_cents` in the enrolment export** (`lib/Registry/DAO/AdminDashboard.pm:364-368`) from staff without finances, so the screens and `list_programs` agree. Call 12, Tasks 5 and 15.
6. **Refresh-token reuse has a 30-second grace.** The previous refresh token stays valid for 30 seconds after it is exchanged, so a retry after a lost response gets tokens rather than a revoked grant; reuse at 30 seconds or later cancels the whole connection, as the spec says. A retry within the grace retires the pair the last exchange minted, so one old token never has more than one live pair, and none is minted after the grace. Call 22. Task 3 pins both sides of the boundary exactly (`a rotated refresh token presented again within 30 seconds returns a new pair and retires the pair it first bought` at 29 s, `reusing a rotated refresh token revokes the whole grant` at 30 s), aging `rotated_at` with `Test::Registry::Connector::rotated_seconds_ago` inside the test's own transaction, so both statements read one `now()`; Task 9 checks the same at the endpoints.
7. **Rate limits are as Task 11b says:** per person, 300 a minute, after the credential is verified; unknown credentials per IP, 100 a minute, with 429 before any lookup once an IP is over; sign-in and token endpoints 10 a minute per IP. Call 21.
8. **MCP is pinned at exactly 0.15** (`requires 'MCP', '== 0.15';`). Task 1.
9. **The SDK's protocol path.** MCP 0.15 speaks revision 2026-07-28 and answers older clients' `initialize` through `MCP::Server::Legacy`, which its own docs say "will be removed in a future release". claude.ai uses that path today. The README also calls dynamic client registration deprecated in that revision, in favour of Client ID Metadata Documents. The exact pin (Task 1) holds 0.15; upgrading is a deliberate change.
10. **Decided (perigrin, 2026-12-05): authenticated requests get a higher limit.** See call 21 and Task 11b. `/oauth/token` and `/oauth/register` still get the login tier (10 a minute per IP): at one refresh an hour per studio, that holds about 600 studios per claude.ai address.
11. **The spec's "public price from `free_for_public`".** `free_for_public` returns seats, not a price (`lib/Registry/DAO/Resource.pm:319-324`). Task 14 takes prices from `OfferVersion->choosable_for` and open seats from `capacity - committed_units`, as the spec's Revenue section says. It also uses no `free_for_public`, because that method returns 0 whenever a child waits.
12. **What "upcoming" means for `booked_revenue`.** Owed instalments belong to bookings that may have started already (a term in progress still owes). The plan counts every pending or failed instalment row, grouped by program, rather than only programs not yet begun.

Decided in a second round, the same day:

13. **Every MCP tool call is metered, unpriced** on a new `connector_tool_calls` meter, with the tool name as its label. Call 23, Task 11c.
14. **Redirect URIs match exactly, loopback included**, as the spec says. Task 19 confirms Claude Code registers the port it listens on; if it does not, the executor stops and asks. Call 6.
15. **The spec says signed-in requests are counted against their person once the credential is verified** (Task 11b), in its rate-limit bullet.

Not ruled on, and kept as the planner's calls (Task 20 is where either would be revisited):

- **Public clients only.** The plan answers every registration as `token_endpoint_auth_method: none`, as the spec's table implies, and stores no client secrets. If the release gate shows claude.ai insists on a secret, that is a follow-up task.
- **CORS.** Only the metadata documents send `Access-Control-Allow-Origin`. The spec's end-to-end check mentions proving CORS; the plan assumes claude.ai calls registration, token and `/mcp` server-side.

Questions 9 to 12 stand as written. Execution is subagent-driven through a git-zhi chain, one PR per plan PR.
