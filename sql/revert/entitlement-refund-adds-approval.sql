-- ABOUTME: Clears the stored entitlement-refund workflow again, in registry only.
-- ABOUTME: Import then rebuilds the shape the reverted code ships; the new steps only ever existed as rows import wrote.

-- Revert registry:entitlement-refund-adds-approval from pg

BEGIN;

SET client_min_messages = 'warning';

DO $$
DECLARE
    wf uuid;
BEGIN
    FOR wf IN SELECT id FROM registry.workflows WHERE slug = 'entitlement-refund' LOOP
        DELETE FROM registry.entitlement_requests WHERE workflow_run_id IN (SELECT id FROM registry.workflow_runs WHERE workflow_id = wf);
        -- Nothing in a refund run should hold a seat or an offer, but both name a run with no cascade.
        DELETE FROM registry.waitlist_entries WHERE workflow_run_id IN (SELECT id FROM registry.workflow_runs WHERE workflow_id = wf);
        DELETE FROM registry.holds          WHERE workflow_run_id IN (SELECT id FROM registry.workflow_runs WHERE workflow_id = wf);
        DELETE FROM registry.workflow_runs  WHERE workflow_id = wf;
        DELETE FROM registry.workflow_steps WHERE workflow_id = wf;
        DELETE FROM registry.workflows      WHERE id = wf;
    END LOOP;
END $$;

COMMIT;
