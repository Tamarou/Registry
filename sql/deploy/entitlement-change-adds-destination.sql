-- ABOUTME: Clears the stored entitlement-change workflow, in registry only, so import rebuilds it with choose-destination.
-- ABOUTME: A change now picks its destination in its own step, and may move to listed offers or the same program.

-- Deploy registry:entitlement-change-adds-destination to pg
-- requires: payments-status-adds-cancelled

BEGIN;

SET client_min_messages = 'warning';

-- Workflow::from_yaml returns an existing workflow untouched, so the stored
-- copy goes and `registry workflow import` writes the new shape. In-flight
-- runs go with it: a run at hold-target would find no destination chosen.
-- Registry only: a migration never overwrites a tenant's copy.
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
