-- ABOUTME: Verify that registry has copy_workflow and that no schema's copies stored templates.
-- ABOUTME: Checked in every schema, because clone_schema gives each tenant its own copy of the function.

-- Verify registry:copy-workflow-without-templates on pg

BEGIN;

DO $$
DECLARE
    s name;
BEGIN
    -- Fails when registry has none.
    PERFORM 'registry.copy_workflow(text, uuid, text)'::regprocedure;

    FOR s IN
        SELECT n.nspname FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
         WHERE p.proname = 'copy_workflow' AND p.prosrc ILIKE '%template%'
    LOOP
        RAISE EXCEPTION 'copy-workflow-without-templates: %.copy_workflow still copies templates', s;
    END LOOP;
END $$;

ROLLBACK;
