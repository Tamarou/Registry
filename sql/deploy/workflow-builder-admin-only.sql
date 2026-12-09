-- ABOUTME: Narrows workflow-creation and every workflow a builder run made to admin, in registry and every tenant schema.
-- ABOUTME: from_yaml never updates a stored workflow, and the gate reads each schema's own row.

-- Deploy registry:workflow-builder-admin-only to pg
-- requires: tenant-signup-review-label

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
        -- Builder-made workflows carried the builder's roles and may hold admin
        -- step classes. The step's result names the new workflow as `workflow`
        -- in its run's data; `workflow_id` and a `workflows` list are the other
        -- shapes a run's data has taken. Narrowing too much is the safe error.
        EXECUTE format($sql$
            UPDATE %1$I.workflows w
               SET roles = ARRAY['admin']
             WHERE w.slug = 'workflow-creation'
                OR w.id::text IN (
                    SELECT v
                      FROM %1$I.workflow_runs r
                      JOIN %1$I.workflow_steps st ON st.workflow_id = r.workflow_id
                       AND st.class = 'Registry::DAO::WorkflowSteps::CreateWorkflow',
                    LATERAL (
                        SELECT r.data->>'workflow' AS v
                        UNION ALL SELECT r.data->>'workflow_id'
                        UNION ALL SELECT jsonb_array_elements_text(
                            CASE WHEN jsonb_typeof(r.data->'workflows') = 'array' THEN r.data->'workflows' ELSE '[]'::jsonb END)
                    ) ids
                )
        $sql$, s);
    END LOOP;
END $$;

COMMIT;
