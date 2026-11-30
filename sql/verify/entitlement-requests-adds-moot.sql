-- ABOUTME: Verify every schema with entitlement_requests accepts the moot state.
-- ABOUTME: Reads each state constraint's definition; passes when no schema has the table.

-- Verify registry:entitlement-requests-adds-moot on pg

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
        CONTINUE WHEN to_regclass(format('%I.entitlement_requests', s)) IS NULL;
        IF NOT EXISTS (
            SELECT 1 FROM pg_constraint
             WHERE conrelid = format('%I.entitlement_requests', s)::regclass
               AND conname = 'entitlement_requests_state_check' AND pg_get_constraintdef(oid) LIKE '%moot%'
        ) THEN
            RAISE EXCEPTION 'schema % does not accept the moot request state', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
