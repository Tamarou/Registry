-- ABOUTME: Back to refunds recorded against an entitlement alone, not the payment they returned money on.
-- ABOUTME: In registry and every tenant schema.

-- Revert registry:entitlement-refunds-name-their-payment from pg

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
        CONTINUE WHEN to_regclass(format('%I.entitlement_refunds', s)) IS NULL;
        EXECUTE format('ALTER TABLE %I.entitlement_refunds DROP COLUMN payment_id', s);
    END LOOP;
END $$;

COMMIT;
