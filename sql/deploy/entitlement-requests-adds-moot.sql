-- ABOUTME: A request whose booking ended, or whose run finished, before an admin decided it becomes moot, not pending forever.
-- ABOUTME: Moot has a decided_at and no decided_by; built in registry and every tenant schema, and clone_schema gives new tenants the same.

-- Deploy registry:entitlement-requests-adds-moot to pg
-- requires: entitlement-refund-adds-approval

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

        EXECUTE format('ALTER TABLE %I.entitlement_requests DROP CONSTRAINT entitlement_requests_state_check', s);
        EXECUTE format($f$ALTER TABLE %I.entitlement_requests ADD CONSTRAINT entitlement_requests_state_check
            CHECK (state IN ('pending', 'approved', 'declined', 'moot'))$f$, s);
        -- Pending has neither; moot has when it became moot but no admin; decided has both.
        EXECUTE format('ALTER TABLE %I.entitlement_requests DROP CONSTRAINT entitlement_requests_decided', s);
        EXECUTE format($f$ALTER TABLE %I.entitlement_requests ADD CONSTRAINT entitlement_requests_decided CHECK (
            num_nonnulls(decided_by, decided_at) = CASE state WHEN 'pending' THEN 0 WHEN 'moot' THEN 1 ELSE 2 END
            AND (state <> 'moot' OR decided_at IS NOT NULL)
        )$f$, s);
    END LOOP;
END $$;

COMMIT;
