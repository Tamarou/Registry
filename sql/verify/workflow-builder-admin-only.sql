-- ABOUTME: Verify no stored workflow-creation row, in registry or any tenant schema, lets anyone but admin run it.
-- ABOUTME: Passes when the workflow is absent (pre-import); checks every schema deploy touched.

-- Verify registry:workflow-builder-admin-only on pg

BEGIN;

DO $$
DECLARE
    s     name;
    wider boolean;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.workflows', s)) IS NULL;
        EXECUTE format($sql$SELECT EXISTS (SELECT 1 FROM %I.workflows
                         WHERE slug = 'workflow-creation' AND roles IS DISTINCT FROM ARRAY['admin'])$sql$, s)
           INTO wider;
        IF wider THEN
            RAISE EXCEPTION 'workflow-creation in % is stored with roles other than [admin]', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
