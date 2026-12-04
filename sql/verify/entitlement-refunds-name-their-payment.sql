-- ABOUTME: Verify every entitlement_refunds table, registry's and each tenant's, has its payment_id column.
-- ABOUTME: Checked per schema, because a tenant's refund records live in its own schema.

-- Verify registry:entitlement-refunds-name-their-payment on pg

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
        CONTINUE WHEN to_regclass(format('%I.entitlement_refunds', s)) IS NULL;
        IF NOT EXISTS (SELECT 1 FROM pg_attribute
                        WHERE attrelid = format('%I.entitlement_refunds', s)::regclass
                          AND attname = 'payment_id' AND NOT attisdropped) THEN
            RAISE EXCEPTION '%.entitlement_refunds has no payment_id', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
