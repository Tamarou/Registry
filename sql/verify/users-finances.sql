-- ABOUTME: Verify every schema with users has the finances column.
-- ABOUTME: Without it the permission check could not read who may see the money.

-- Verify registry:users-finances on pg

BEGIN;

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
        IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                        WHERE table_schema = s AND table_name = 'users' AND column_name = 'finances') THEN
            RAISE EXCEPTION '%.users has no finances column', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
