-- ABOUTME: Verify the index on the person and the start of a run is in registry and every tenant schema with workflow_runs,
-- ABOUTME: over all runs, and valid. Fails naming the schema.

-- Verify registry:workflow-runs-starter-index on pg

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
        CONTINUE WHEN to_regclass(format('%I.workflow_runs', s)) IS NULL;

        IF NOT EXISTS (SELECT 1 FROM pg_index
                        WHERE indexrelid = to_regclass(format('%I.workflow_runs_expr_created_at_idx', s))
                          AND indrelid = to_regclass(format('%I.workflow_runs', s))
                          AND indisvalid AND indpred IS NULL
                          AND pg_get_indexdef(indexrelid) LIKE '%(data -> ''user''::text) ->> ''id''::text)), created_at DESC)') THEN
            RAISE EXCEPTION 'workflow_runs in schema % lacks its index on the person and the start of a run', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
