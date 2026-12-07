-- ABOUTME: Drops the finances flag from users in registry and every tenant schema.
-- ABOUTME: Staff who were granted finances lose it; nothing else refers to the column.

-- Revert registry:users-finances from pg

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
        CONTINUE WHEN to_regclass(format('%I.users', s)) IS NULL;
        EXECUTE format('ALTER TABLE %I.users DROP COLUMN finances', s);
    END LOOP;
END $$;

COMMIT;
