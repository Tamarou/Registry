-- ABOUTME: Revert tenant-brands: drops registry.tenant_brands and every tenant's brand with it.
-- ABOUTME: registry.tenants is untouched; pages fall back to each tenant's name.

-- Revert registry:tenant-brands from pg

BEGIN;

DROP TABLE IF EXISTS registry.tenant_brands;

COMMIT;
