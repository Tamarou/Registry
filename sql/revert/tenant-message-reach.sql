-- ABOUTME: Revert tenant-message-reach: drops message_reach from registry.tenants and from every tenant schema's copy of it.
-- ABOUTME: A tenant cloned after deploy holds the column in its copy of tenants, so each copy loses it too.

-- Revert registry:tenant-message-reach from pg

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
        CONTINUE WHEN to_regclass(format('%I.tenants', s)) IS NULL;
        EXECUTE format('ALTER TABLE %I.tenants DROP COLUMN IF EXISTS message_reach', s);
    END LOOP;
END $$;

COMMIT;
