# ABOUTME: Architecture Decision Record: a tenant can move to its own install of Registry, where it is the platform tenant.
# ABOUTME: Says where a tenant's data must be kept for that, what is in the wrong place today, and which test guards it.

# ADR 009: A Tenant Can Leave With What Is Its Own

**Status:** Accepted 2026-12-26 by perigrin.

**perigrin's words:** "tenants should be able to pick up and move to their own
platform (a separate install of Registry where their tenant becomes the
platform tenant)". It was a reason for the first `templates` table, and nobody
wrote it down. The first design of `theme_pages` broke it because of that.

## Context

- The platform is a tenant too. Its schema is `registry`, and that holds the same
  tables as every other tenant's. So what a tenant keeps in its own schema means
  the same when that schema becomes `registry` somewhere else.
- Shared tables of the `registry` schema hold data of tenants as well. A copy of
  the tenant's schema leaves that behind.
- The tools for a move do not exist, and this decision does not build them. It
  keeps new work from making the move harder.

## Decision

1. **What is a tenant's own is kept in its own schema.** That is what it made,
   chose or was told by its families: its pages, settings, programs, people and
   messages.
2. **A shared table holds only what the platform itself needs** to find a tenant
   or do business with it: its address, its terms, what it owes, who may sign in.
3. **Nothing a tenant keeps depends on the name of its schema or on an id of the
   platform's.** Where a person is named by id, the reader copes when there is
   nobody of that id.
4. **A version of the theme is never taken out of Registry** once a release has
   shipped it. A tenant's own pages are made from one version, and the install it
   moves to must have that one. The numbers have no gaps.
5. **Nothing treats a page as special because it is the platform's.** A page of
   the platform that a tenant could not have, such as our own front page, is an
   exception to list here.

## What is in the wrong place today

These are left for the project that builds the move. Until then the list may
only get shorter.

| Data | Where | What a move has to do |
|---|---|---|
| Name, magic link expiry, whom messages reach | `registry.tenants`: `name`, `magic_link_expiry_hours`, `message_reach` | copy |
| How the platform finds it, and when and from where it signed up | `registry.tenants`: `id`, `slug`, `created_at`, `created_from_ip` | stay behind. The new install has its own row for the platform |
| Brand and logo | `registry.tenant_brands` | copy |
| Contact and billing profile | `registry.tenant_profiles` | copy |
| Who works there, and in which role | `registry.tenant_users` | copy, with their accounts and passkeys |
| Domains | `registry.tenant_domains`, and `canonical_domain` of `registry.tenants` | point them at the new install |
| Stripe account | `registry.tenants`: `stripe_connect_account_id`, `stripe_charges_enabled`, `stripe_details_submitted` | connect it again. As the platform it sells for itself |
| What it holds from the platform | `registry.entitlements` | ends. A platform holds its own |
| Who it is to Stripe as a customer of the platform | `registry.tenants`: `stripe_customer_id` | stays behind |
| Its place on the platform's own waitlist for signing up | `registry.waitlist_entries` | stays behind |
| Usage, webhooks, events of subscriptions, tokens of connected apps | `registry.metering_events`, `registry.webhook_events`, `registry.subscription_events`, `registry.oauth_tokens`, `registry.oauth_authorization_codes` | stay behind |
| The front page | `registry-storefront`, our own marketing page | the new platform needs its own storefront there |

A passkey belongs to one domain. A tenant that leaves with its own domain keeps
its passkeys, and one that was on a subdomain of ours does not.

## Consequences

- `theme_settings` and `theme_pages` are in each tenant's schema.
  `t/controller/theme-moves.t` moves them, and nothing else, to a fresh install,
  where the pages are shown.
- `t/database/tenant-data-is-in-its-schema.t` holds the list of the shared places
  that name a tenant, and the columns of `registry.tenants`. A new one fails the
  test, which points here.
- Each version of the theme has to be looked after for as long as Registry is.
  Fixes for security and access go into every version. That is the price of
  rule 4, so new versions should be few.
- A shared setting is a little easier to read than one in the tenant's schema.
  We give that up.
