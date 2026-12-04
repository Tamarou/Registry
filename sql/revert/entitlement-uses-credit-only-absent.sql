-- ABOUTME: Drops the rule that only an absence may name a make-up credit, in registry and every tenant schema.
-- ABOUTME: Nothing is lost: the constraint only restricts rows.

-- Revert registry:entitlement-uses-credit-only-absent from pg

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
        CONTINUE WHEN to_regclass(format('%I.entitlement_uses', s)) IS NULL;
        EXECUTE format('ALTER TABLE %I.entitlement_uses DROP CONSTRAINT entitlement_uses_credit_only_absent', s);
    END LOOP;
END $$;

COMMIT;
