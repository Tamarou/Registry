-- ABOUTME: Verify no schema's user-creation first step is still the base class: each names PeopleLanding or a tenant's own class.
-- ABOUTME: A schema without the workflow, or without the tables, passes.

-- Verify registry:user-creation-people-landing on pg

BEGIN;

DO $$
DECLARE
    s     name;
    stale boolean;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.workflows', s)) IS NULL
                   OR to_regclass(format('%I.workflow_steps', s)) IS NULL;
        EXECUTE format($f$
            SELECT EXISTS (SELECT 1 FROM %1$I.workflow_steps st JOIN %1$I.workflows w ON w.id = st.workflow_id
                            WHERE w.slug = 'user-creation' AND st.slug = w.first_step
                              AND st.class = 'Registry::DAO::WorkflowStep')
        $f$, s) INTO stale;
        IF stale THEN
            RAISE EXCEPTION 'user-creation-people-landing: %.user-creation first step is still the base class', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
