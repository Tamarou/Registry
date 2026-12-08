-- ABOUTME: Verify registry's stored entitlement-refund, if any, has the decide and await-approval steps.
-- ABOUTME: Passes when the workflow is absent (before import) and once import has rebuilt it from the current YAML.

-- Verify registry:entitlement-refund-adds-approval on pg

BEGIN;

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM registry.workflows WHERE slug = 'entitlement-refund')
       AND (SELECT count(*) FROM registry.workflows w JOIN registry.workflow_steps s ON s.workflow_id = w.id
             WHERE w.slug = 'entitlement-refund' AND s.slug IN ('decide', 'await-approval')) < 2 THEN
        RAISE EXCEPTION 'entitlement-refund is stored without its decide and await-approval steps';
    END IF;
END $$;

ROLLBACK;
