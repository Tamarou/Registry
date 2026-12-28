-- ABOUTME: Verify every schema's admin-dashboard first step carries metadata: the deployed home, or a copy the deploy kept.
-- ABOUTME: A first step left on no metadata (NULL or an empty object) fails; a schema without the workflow or the tables passes.

-- Verify registry:admin-dashboard-home on pg

BEGIN;

-- The deploy skipped exactly the copies whose metadata was not empty, so a
-- schema whose first step has no metadata now is one the deploy did not reach.
DO $$
DECLARE
    s     name;
    empty boolean;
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
                            WHERE w.slug = 'admin-dashboard' AND st.slug = w.first_step
                              AND coalesce(st.metadata, '{}'::jsonb) = '{}'::jsonb)
        $f$, s) INTO empty;
        IF empty THEN
            RAISE EXCEPTION 'admin-dashboard-home: %.admin-dashboard first step has no home metadata', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
