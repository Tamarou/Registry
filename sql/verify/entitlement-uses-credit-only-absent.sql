-- ABOUTME: Verify every schema's entitlement uses refuse a make-up credit on any mark but absent.
-- ABOUTME: Checked per schema, because a tenant's uses live in its own schema.

-- Verify registry:entitlement-uses-credit-only-absent on pg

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
        CONTINUE WHEN to_regclass(format('%I.entitlement_uses', s)) IS NULL;
        IF NOT EXISTS (
            SELECT 1 FROM pg_constraint
             WHERE conrelid = format('%I.entitlement_uses', s)::regclass
               AND conname = 'entitlement_uses_credit_only_absent'
        ) THEN
            RAISE EXCEPTION 'entitlement_uses in % lacks entitlement_uses_credit_only_absent', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
