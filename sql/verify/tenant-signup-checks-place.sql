-- ABOUTME: Verify registry's stored tenant-signup, if any, opens with the step that checks for a place.
-- ABOUTME: Passes when the workflow is absent (before import) and once import has rebuilt it from the current YAML.

-- Verify registry:tenant-signup-checks-place on pg

BEGIN;

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM registry.workflows WHERE slug = 'tenant-signup')
       AND NOT EXISTS (
        SELECT 1 FROM registry.workflows w JOIN registry.workflow_steps s ON s.workflow_id = w.id
         WHERE w.slug = 'tenant-signup' AND s.class = 'Registry::DAO::WorkflowSteps::SignupPlace'
    ) THEN
        RAISE EXCEPTION 'tenant-signup is stored without its place-checking first step';
    END IF;
END $$;

ROLLBACK;
