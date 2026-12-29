-- ABOUTME: Drops offers.removed_at, and so the record of which offers were removed, from registry and every tenant schema,
-- ABOUTME: including tenants clone_schema provisioned since deploy.

-- Revert registry:offers-removed-at from pg

BEGIN;

SET client_min_messages = 'warning';

-- A signup that is still open has cloned the column, and the loop below would not see its tenant.
LOCK TABLE registry.tenants IN SHARE ROW EXCLUSIVE MODE;

DO $$
DECLARE
    s name;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.offers', s)) IS NULL;
        EXECUTE format('ALTER TABLE %I.offers DROP COLUMN IF EXISTS removed_at', s);
    END LOOP;
END $$;

COMMIT;
