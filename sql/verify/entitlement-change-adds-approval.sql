-- ABOUTME: Verify registry's stored entitlement-change, if any, has the await-approval step.
-- ABOUTME: Passes when the workflow is absent (before import) and once import has rebuilt it from the current YAML.

-- Verify registry:entitlement-change-adds-approval on pg

BEGIN;

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM registry.workflows WHERE slug = 'entitlement-change')
       AND NOT EXISTS (SELECT 1 FROM registry.workflows w JOIN registry.workflow_steps s ON s.workflow_id = w.id
             WHERE w.slug = 'entitlement-change' AND s.slug = 'await-approval') THEN
        RAISE EXCEPTION 'entitlement-change is stored without an await-approval step';
    END IF;
END $$;

ROLLBACK;
