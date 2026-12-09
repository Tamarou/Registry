-- ABOUTME: Restores admin and staff as the stored workflow-creation roles in registry and every tenant schema.
-- ABOUTME: Only workflow-creation is restored; which builder-made workflows were wider is not recorded.

-- Revert registry:workflow-builder-admin-only from pg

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
        CONTINUE WHEN to_regclass(format('%I.workflows', s)) IS NULL;
        EXECUTE format($sql$UPDATE %I.workflows SET roles = ARRAY['admin','staff'] WHERE slug = 'workflow-creation'$sql$, s);
    END LOOP;
END $$;

COMMIT;
