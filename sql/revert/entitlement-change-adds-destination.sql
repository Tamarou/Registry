-- ABOUTME: Clears the stored entitlement-change workflow again, in registry only.
-- ABOUTME: Import then rebuilds the shape the reverted code ships; the new step only ever existed as rows import wrote.

-- Revert registry:entitlement-change-adds-destination from pg

BEGIN;

SET client_min_messages = 'warning';

DO $$
DECLARE
    wf uuid;
BEGIN
    FOR wf IN SELECT id FROM registry.workflows WHERE slug = 'entitlement-change' LOOP
        DELETE FROM registry.workflow_runs  WHERE workflow_id = wf;
        DELETE FROM registry.workflow_steps WHERE workflow_id = wf;
        DELETE FROM registry.workflows      WHERE id = wf;
    END LOOP;
END $$;

COMMIT;
