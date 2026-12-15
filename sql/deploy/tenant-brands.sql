-- ABOUTME: A tenant's brand: display name, logo and accent colour, one row per tenant.
-- ABOUTME: Its own table so the logo bytes are not read by every SELECT * over registry.tenants.

-- Deploy registry:tenant-brands to pg
-- requires: retire-stale-workflows

BEGIN;

SET client_min_messages = 'warning';

-- logo_type and logo_sha256 reach a response header and a URL, so each is held
-- to the exact values the logo route serves.
CREATE TABLE registry.tenant_brands (
    tenant_id    uuid PRIMARY KEY REFERENCES registry.tenants (id) ON DELETE CASCADE,
    display_name text CHECK (display_name IS NULL OR length(btrim(display_name)) BETWEEN 1 AND 80),
    accent_color text CHECK (accent_color IS NULL OR accent_color ~ '^#[0-9a-f]{6}$'),
    logo         bytea CHECK (logo IS NULL OR octet_length(logo) <= 262144),
    logo_type    text CHECK (logo_type IS NULL OR logo_type IN ('image/svg+xml', 'image/png', 'image/webp')),
    logo_sha256  text CHECK (logo_sha256 IS NULL OR logo_sha256 ~ '^[0-9a-f]{64}$'),
    updated_at   timestamptz NOT NULL DEFAULT now(),
    updated_by   uuid,   -- no FK: a tenant-local admin (ADR 007) is not in registry.users
    CONSTRAINT tenant_brands_logo_triple
        CHECK ((logo IS NULL) = (logo_type IS NULL) AND (logo IS NULL) = (logo_sha256 IS NULL))
);

-- The platform's display name is data, not a literal in templates.
INSERT INTO registry.tenant_brands (tenant_id, display_name)
VALUES ('00000000-0000-0000-0000-000000000000', 'Tiny Art Empire')
ON CONFLICT (tenant_id) DO NOTHING;

COMMIT;
