-- Verify registry:clone-schema-keeps-triggers on pg

BEGIN;

SELECT 1 / (to_regprocedure('registry.sync_tenant_code()') IS NOT NULL)::int;

-- Re-runs the sync (rolled back below); a tenant it cannot sync fails verify.
DO $$
DECLARE
    failed text[] := registry.sync_tenant_code();
BEGIN
    IF cardinality(failed) > 0 THEN
        RAISE EXCEPTION 'sync_tenant_code could not sync tenants: %', array_to_string(failed, ', ');
    END IF;
    IF pg_get_functiondef('registry.clone_schema(text, text, boolean, boolean)'::regprocedure) NOT LIKE '%pg_get_triggerdef%' THEN
        RAISE EXCEPTION 'clone_schema does not copy triggers with pg_get_triggerdef';
    END IF;
END $$;

ROLLBACK;
