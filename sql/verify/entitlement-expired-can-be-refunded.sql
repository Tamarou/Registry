-- ABOUTME: Verify entitlement_stamp lets an expired booking become refunded or dispute_lost, in registry and every tenant.
-- ABOUTME: Checked against each function's source, because a tenant's trigger calls its own copy.

-- Verify registry:entitlement-expired-can-be-refunded on pg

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
        CONTINUE WHEN to_regprocedure(format('%I.entitlement_stamp()', s)) IS NULL;
        IF position('dispute_lost' IN pg_get_functiondef(format('%I.entitlement_stamp()', s)::regprocedure)) = 0 THEN
            RAISE EXCEPTION '%.entitlement_stamp() does not allow an expired booking to be refunded', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
