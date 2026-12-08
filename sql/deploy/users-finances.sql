-- ABOUTME: A finances flag on each studio's users, so an administrator can let a staff member see the money.
-- ABOUTME: In registry and every tenant schema, appended last so copy_user's SELECT * keeps lining up.

-- Deploy registry:users-finances to pg
-- requires: oauth-connector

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
        EXECUTE format('ALTER TABLE %I.users ADD COLUMN finances boolean NOT NULL DEFAULT false', s);
    END LOOP;
END $$;

COMMIT;
