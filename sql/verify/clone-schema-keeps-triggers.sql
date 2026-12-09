-- Verify registry:clone-schema-keeps-triggers on pg

BEGIN;

SELECT 1 / (to_regprocedure('registry.sync_tenant_code()') IS NOT NULL)::int;

DO $$
BEGIN
    IF pg_get_functiondef('registry.clone_schema(text, text, boolean, boolean)'::regprocedure) NOT LIKE '%pg_get_triggerdef%' THEN
        RAISE EXCEPTION 'clone_schema does not copy triggers with pg_get_triggerdef';
    END IF;
END $$;

ROLLBACK;
