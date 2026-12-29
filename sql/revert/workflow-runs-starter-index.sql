-- ABOUTME: Drops the index on the person that the data of a run names from registry and every tenant schema,
-- ABOUTME: including tenants clone_schema provisioned since deploy.

-- Revert registry:workflow-runs-starter-index from pg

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
        EXECUTE format('DROP INDEX IF EXISTS %I.workflow_runs_expr_created_at_idx', s);
    END LOOP;
END $$;

COMMIT;
