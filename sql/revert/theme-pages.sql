-- ABOUTME: Drops theme_pages, and so every tenant's own pages, from registry and every tenant schema,
-- ABOUTME: and the two theme columns from registry.tenants and every tenant schema's copy of it.

-- Revert registry:theme-pages from pg

BEGIN;

SET client_min_messages = 'warning';

-- The schema names are read whole before the first ALTER: a loop still reading
-- registry.tenants may not alter it.
DO $$
DECLARE
    s name;
BEGIN
    FOREACH s IN ARRAY ARRAY(
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    )
    LOOP
        EXECUTE format('DROP TABLE IF EXISTS %I.theme_pages', s);
        CONTINUE WHEN to_regclass(format('%I.tenants', s)) IS NULL;
        EXECUTE format('ALTER TABLE %I.tenants DROP COLUMN IF EXISTS theme_version, DROP COLUMN IF EXISTS theme_is_own', s);
    END LOOP;
END $$;

COMMIT;
