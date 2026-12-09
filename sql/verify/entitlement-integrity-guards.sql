-- ABOUTME: Verify every schema's entitlements carry the payer CHECKs and its stamp function the period guards.
-- ABOUTME: A tenant's trigger calls its own copy of the function, so each is read.

-- Verify registry:entitlement-integrity-guards on pg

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
        IF (SELECT count(*) FROM pg_constraint
             WHERE conrelid = format('%I.entitlements', s)::regclass
               AND conname IN ('entitlements_child_has_payer', 'entitlements_payer_not_holder')) <> 2 THEN
            RAISE EXCEPTION '%.entitlements lacks a payer CHECK', s;
        END IF;
        -- A tenant cloned since has no copy of its own: its trigger calls registry's.
        CONTINUE WHEN to_regprocedure(format('%I.entitlement_stamp()', s)) IS NULL;
        IF position('priceops.period_change' IN pg_get_functiondef(format('%I.entitlement_stamp()', s)::regprocedure)) = 0 THEN
            RAISE EXCEPTION '%.entitlement_stamp() does not guard an active period', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
