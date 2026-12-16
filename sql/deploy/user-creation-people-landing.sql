-- ABOUTME: user-creation's first step names PeopleLanding, its landing page's class, in registry and every tenant schema.
-- ABOUTME: Only a first step still on the base class moves; a copy edited to another class is kept and named in a NOTICE.

-- Deploy registry:user-creation-people-landing to pg
-- requires: workflow-requires-holding

BEGIN;

-- No client_min_messages = warning here: the NOTICE naming each kept edit is
-- the deploy's report of what it skipped.

-- `workflow import` leaves an existing workflow alone, so the YAML's new class
-- reaches no stored row. A schema without the workflow, or without the tables,
-- has nothing to move.
DO $$
DECLARE
    s    name;
    kept record;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.workflows', s)) IS NULL
                   OR to_regclass(format('%I.workflow_steps', s)) IS NULL;
        EXECUTE format($f$
            UPDATE %1$I.workflow_steps st SET class = 'Registry::DAO::WorkflowSteps::PeopleLanding'
              FROM %1$I.workflows w
             WHERE w.id = st.workflow_id AND w.slug = 'user-creation' AND st.slug = w.first_step
               AND st.class = 'Registry::DAO::WorkflowStep'
        $f$, s);
        FOR kept IN EXECUTE format($f$
            SELECT st.class FROM %1$I.workflow_steps st JOIN %1$I.workflows w ON w.id = st.workflow_id
             WHERE w.slug = 'user-creation' AND st.slug = w.first_step
               AND st.class <> 'Registry::DAO::WorkflowSteps::PeopleLanding'
        $f$, s)
        LOOP
            RAISE NOTICE 'user-creation-people-landing: kept %.user-creation first step class %, edited from the default', s, kept.class;
        END LOOP;
    END LOOP;
END $$;

COMMIT;
