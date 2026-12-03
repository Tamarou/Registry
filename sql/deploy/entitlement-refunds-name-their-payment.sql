-- ABOUTME: A refund recorded against an entitlement names the payment it returned money on.
-- ABOUTME: In registry and every tenant schema; tenants cloned after copy registry's column. Earlier rows stay NULL: its share payment.

-- Deploy registry:entitlement-refunds-name-their-payment to pg
-- requires: entitlement-change-adds-destination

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
        EXECUTE format($f$
            ALTER TABLE %1$I.entitlement_refunds
                ADD COLUMN payment_id uuid REFERENCES %1$I.payments(id)
        $f$, s);
    END LOOP;
END $$;

COMMIT;
