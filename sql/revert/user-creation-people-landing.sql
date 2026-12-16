-- ABOUTME: user-creation's first step returns to the base class where it names PeopleLanding, in registry and every tenant schema.
-- ABOUTME: A copy edited to any other class is left as it is.

-- Revert registry:user-creation-people-landing from pg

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
        CONTINUE WHEN to_regclass(format('%I.workflows', s)) IS NULL
                   OR to_regclass(format('%I.workflow_steps', s)) IS NULL;
        EXECUTE format($f$
            UPDATE %1$I.workflow_steps st SET class = 'Registry::DAO::WorkflowStep'
              FROM %1$I.workflows w
             WHERE w.id = st.workflow_id AND w.slug = 'user-creation' AND st.slug = w.first_step
               AND st.class = 'Registry::DAO::WorkflowSteps::PeopleLanding'
        $f$, s);
    END LOOP;
END $$;

COMMIT;
