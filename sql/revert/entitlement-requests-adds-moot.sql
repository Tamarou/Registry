-- ABOUTME: Puts back the request states without moot, in registry and every tenant schema.
-- ABOUTME: A moot request had nothing decided and nothing waiting on it, so the revert deletes them.

-- Revert registry:entitlement-requests-adds-moot from pg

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
        CONTINUE WHEN to_regclass(format('%I.entitlement_requests', s)) IS NULL;

        EXECUTE format($f$DELETE FROM %I.entitlement_requests WHERE state = 'moot'$f$, s);
        EXECUTE format('ALTER TABLE %I.entitlement_requests DROP CONSTRAINT entitlement_requests_state_check', s);
        EXECUTE format($f$ALTER TABLE %I.entitlement_requests ADD CONSTRAINT entitlement_requests_state_check
            CHECK (state IN ('pending', 'approved', 'declined'))$f$, s);
        EXECUTE format('ALTER TABLE %I.entitlement_requests DROP CONSTRAINT entitlement_requests_decided', s);
        EXECUTE format($f$ALTER TABLE %I.entitlement_requests ADD CONSTRAINT entitlement_requests_decided CHECK (
            num_nonnulls(decided_by, decided_at) = CASE WHEN state = 'pending' THEN 0 ELSE 2 END
        )$f$, s);
    END LOOP;
END $$;

COMMIT;
