-- ABOUTME: Verify no stored workflow-creation row in registry still admits staff.
-- ABOUTME: Passes when the workflow is absent (pre-import).

-- Verify registry:workflow-builder-admin-only on pg

BEGIN;

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM registry.workflows WHERE slug = 'workflow-creation' AND 'staff' = ANY(roles)) THEN
        RAISE EXCEPTION 'registry workflow-creation still admits staff';
    END IF;
END $$;

ROLLBACK;
