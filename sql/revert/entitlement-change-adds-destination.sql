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
        -- A change run may hold seats; holds.workflow_run_id has no cascade, and
        -- the run is going, so its holds go first and free the seats.
        DELETE FROM registry.holds          WHERE workflow_run_id IN (SELECT id FROM registry.workflow_runs WHERE workflow_id = wf);
        DELETE FROM registry.workflow_runs  WHERE workflow_id = wf;
        DELETE FROM registry.workflow_steps WHERE workflow_id = wf;
        DELETE FROM registry.workflows      WHERE id = wf;
    END LOOP;
END $$;

COMMIT;
