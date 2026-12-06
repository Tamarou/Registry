-- ABOUTME: Clears the stored tenant-signup workflow, in registry only, so import rebuilds it with its first step checking for a place.
-- ABOUTME: Signup's first page now offers the waitlist when today's places are taken, and accepts a mailed place.

-- Deploy registry:tenant-signup-checks-place to pg
-- requires: signup-waitlist-notification-types

BEGIN;

SET client_min_messages = 'warning';

-- Workflow::from_yaml returns an existing workflow untouched, so the stored
-- copy goes and `registry workflow import` writes the new shape. In-flight
-- runs go with it: a signup half done is started again. Registry only: a
-- migration never overwrites a tenant's copy.
DO $$
DECLARE
    wf uuid;
BEGIN
    FOR wf IN SELECT id FROM registry.workflows WHERE slug = 'tenant-signup' LOOP
        DELETE FROM registry.holds          WHERE workflow_run_id IN (SELECT id FROM registry.workflow_runs WHERE workflow_id = wf);
        DELETE FROM registry.workflow_runs  WHERE workflow_id = wf;
        DELETE FROM registry.workflow_steps WHERE workflow_id = wf;
        DELETE FROM registry.workflows      WHERE id = wf;
    END LOOP;
END $$;

COMMIT;
