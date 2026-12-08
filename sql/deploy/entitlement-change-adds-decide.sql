-- ABOUTME: Clears the stored entitlement-change workflow, in registry only, so import rebuilds it with the decide step.
-- ABOUTME: A change now works out its price difference in its own step, and PayChangeFee became PayChangeDifference.

-- Deploy registry:entitlement-change-adds-decide to pg
-- requires: entitlement-refunds-name-their-payment

BEGIN;

SET client_min_messages = 'warning';

-- Workflow::from_yaml returns an existing workflow untouched, so the stored
-- copy goes and `registry workflow import` writes the new shape. In-flight
-- runs go with it: a run that skipped decide has no change_outcome, so
-- hold-target would refuse it, and the pay step it names no longer exists.
-- Registry only: a migration never overwrites a tenant's copy (see
-- t/dao/offer-publishing-tenant-copies.t). A tenant's older copy fails safe:
-- its hold-target step finds no outcome and holds nothing, so nothing is
-- charged until the copy is refreshed.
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
