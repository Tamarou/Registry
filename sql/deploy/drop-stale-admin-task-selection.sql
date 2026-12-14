-- ABOUTME: Removes the admin dashboard's leftover task-selection step, which names the deleted AdminTaskSelection class, in every schema.
-- ABOUTME: A run resting on it moves to its workflow's first step first; `workflow import` leaves existing workflows alone, so only this removes it.

-- Deploy registry:drop-stale-admin-task-selection to pg
-- requires: allowance-per-entitlement

BEGIN;

SET client_min_messages = 'warning';

-- retire-old-workflows deleted the class but not this row, which belongs to
-- admin-dashboard, a workflow still in use. Loading the dashboard looks for a
-- next step, finds this one, and refuses its class, so every visit fails.
DO $$
DECLARE
    s name;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.workflow_steps', s)) IS NULL;

        EXECUTE format($f$
            UPDATE %1$I.workflow_runs r
               SET latest_step_id = (SELECT f.id FROM %1$I.workflow_steps f
                                      WHERE f.workflow_id = st.workflow_id AND f.depends_on IS NULL
                                      ORDER BY f.created_at LIMIT 1)
              FROM %1$I.workflow_steps st
             WHERE r.latest_step_id = st.id
               AND st.class = 'Registry::DAO::WorkflowSteps::AdminTaskSelection'
        $f$, s);
        EXECUTE format($f$
            DELETE FROM %1$I.workflow_steps
             WHERE class = 'Registry::DAO::WorkflowSteps::AdminTaskSelection'
        $f$, s);
    END LOOP;
END $$;

COMMIT;
