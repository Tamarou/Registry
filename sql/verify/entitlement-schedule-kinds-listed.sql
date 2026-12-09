-- ABOUTME: Verify the exclusion names the schedule kind and holds are indexed by resource, in every schema.
-- ABOUTME: Read from the catalog, because each tenant has its own copies.

-- Verify registry:entitlement-schedule-kinds-listed on pg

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
        CONTINUE WHEN to_regclass(format('%I.entitlements', s)) IS NULL;
        IF NOT EXISTS (SELECT 1 FROM pg_constraint
                        WHERE conrelid = format('%I.entitlements', s)::regclass AND contype = 'x'
                          AND pg_get_constraintdef(oid) LIKE '%percentage_of_sales%') THEN
            RAISE EXCEPTION '%.entitlements: the phase exclusion does not name the schedule kind', s;
        END IF;
        IF NOT EXISTS (SELECT 1 FROM pg_indexes
                        WHERE schemaname = s AND tablename = 'holds' AND indexdef LIKE '%(resource_id)') THEN
            RAISE EXCEPTION '%.holds has no index on resource_id', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
