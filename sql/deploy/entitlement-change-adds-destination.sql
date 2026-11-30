-- ABOUTME: Clears the stored entitlement-change workflow, in registry only, so import rebuilds it with choose-destination.
-- ABOUTME: A change now picks its destination in its own step, and may move to listed offers or the same program.

-- Deploy registry:entitlement-change-adds-destination to pg
-- requires: payments-status-adds-cancelled

BEGIN;

SET client_min_messages = 'warning';

-- Workflow::from_yaml returns an existing workflow untouched, so the stored
-- copy goes and `registry workflow import` writes the new shape. In-flight
-- runs go with it: a run at hold-target would find no destination chosen.
-- Registry only: a migration never overwrites a tenant's copy. A tenant's
-- existing copy lacks choose-destination, so its hold-target step finds no
-- destination and refuses the change until the copy is refreshed. That fails
-- safe (nothing is held or moved), and Registry is pre-alpha with no tenants
-- running changes.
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
