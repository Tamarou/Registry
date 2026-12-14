-- ABOUTME: Verify no step in registry or any tenant schema names the deleted AdminTaskSelection class.
-- ABOUTME: Fails with the schema that still holds one.

-- Verify registry:drop-stale-admin-task-selection on pg

BEGIN;

DO $$
DECLARE
    s name;
    left_over bigint;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.workflow_steps', s)) IS NULL;
        EXECUTE format($f$SELECT count(*) FROM %I.workflow_steps
                          WHERE class = 'Registry::DAO::WorkflowSteps::AdminTaskSelection'$f$, s)
           INTO left_over;
        IF left_over > 0 THEN
            RAISE EXCEPTION '% still has % AdminTaskSelection step(s)', s, left_over;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
