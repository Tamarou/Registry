-- ABOUTME: Verify every payments table, registry's and each tenant's, accepts the cancelled status.
-- ABOUTME: Reads each schema's payments_status_check.

-- Verify registry:payments-status-adds-cancelled on pg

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
        CONTINUE WHEN to_regclass(format('%I.payments', s)) IS NULL;
        IF NOT EXISTS (SELECT 1 FROM pg_constraint
                        WHERE conrelid = format('%I.payments', s)::regclass
                          AND conname = 'payments_status_check'
                          AND pg_get_constraintdef(oid) LIKE '%cancelled%') THEN
            RAISE EXCEPTION '%.payments_status_check does not accept cancelled', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
