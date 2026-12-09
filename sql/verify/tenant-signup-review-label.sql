-- ABOUTME: Verify no stored tenant-signup review step still says "Review and pay".
-- ABOUTME: Passes when the workflow is absent (pre-import).

-- Verify registry:tenant-signup-review-label on pg

BEGIN;

DO $$
BEGIN
    IF EXISTS (
        SELECT 1
          FROM registry.workflow_steps s
          JOIN registry.workflows w ON w.id = s.workflow_id
         WHERE w.slug = 'tenant-signup' AND s.slug = 'review' AND s.label = 'Review and pay'
    ) THEN
        RAISE EXCEPTION 'tenant-signup review step still says Review and pay';
    END IF;
END $$;

ROLLBACK;
