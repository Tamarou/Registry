-- ABOUTME: Verify no location-management workflow in registry or any tenant schema still uses CreateLocationWithAddress.
-- ABOUTME: Fails naming the schema that does.

-- Verify registry:rebuild-stale-location-management on pg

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
        EXECUTE format($f$SELECT count(*) FROM %1$I.workflow_steps st JOIN %1$I.workflows w ON w.id = st.workflow_id
                          WHERE w.slug = 'location-management'
                            AND st.class = 'Registry::DAO::WorkflowSteps::CreateLocationWithAddress'$f$, s)
           INTO left_over;
        IF left_over > 0 THEN
            RAISE EXCEPTION '% still has a stale location-management step', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
