-- ABOUTME: Drops theme_pages, and so every tenant's own pages, and theme_settings from registry and every tenant schema,
-- ABOUTME: including tenants clone_schema provisioned since deploy.

-- Revert registry:theme-pages from pg

BEGIN;

SET client_min_messages = 'warning';

DO $$
DECLARE
    s name;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        EXECUTE format('DROP TABLE IF EXISTS %I.theme_pages', s);
        EXECUTE format('DROP TABLE IF EXISTS %I.theme_settings', s);
    END LOOP;
END $$;

COMMIT;
