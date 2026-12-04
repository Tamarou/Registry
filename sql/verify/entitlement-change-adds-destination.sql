-- ABOUTME: Verify registry's stored entitlement-change, if any, has the choose-destination step.
-- ABOUTME: Passes when the workflow is absent (before import) and once import has rebuilt it from the current YAML.

-- Verify registry:entitlement-change-adds-destination on pg

BEGIN;

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM registry.workflows WHERE slug = 'entitlement-change')
       AND NOT EXISTS (
        SELECT 1 FROM registry.workflows w JOIN registry.workflow_steps s ON s.workflow_id = w.id
         WHERE w.slug = 'entitlement-change' AND s.slug = 'choose-destination'
    ) THEN
        RAISE EXCEPTION 'entitlement-change is stored without a choose-destination step';
    END IF;
END $$;

ROLLBACK;
