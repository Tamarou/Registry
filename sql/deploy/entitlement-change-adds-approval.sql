-- ABOUTME: Clears the stored entitlement-change workflow, in registry only, so import rebuilds it with the await-approval step.
-- ABOUTME: A change now waits for an admin when its policy asks for approval, then holds its seat.

-- Deploy registry:entitlement-change-adds-approval to pg
-- requires: entitlement-requests-adds-moot

BEGIN;

SET client_min_messages = 'warning';

-- Workflow::from_yaml returns an existing workflow untouched, so the stored
-- copy goes and `registry workflow import` writes the new shape. In-flight
-- runs go with it: a run past decide has no approval to wait for.
-- Registry only: a migration never overwrites a tenant's copy. A tenant's
-- old copy skips the wait, so a change its policy sends to an admin would
-- be held and charged unapproved until the copy is refreshed; Registry is
-- pre-alpha with no tenants running changes.
DO $$
DECLARE
    wf uuid;
BEGIN
    FOR wf IN SELECT id FROM registry.workflows WHERE slug = 'entitlement-change' LOOP
        -- entitlement_requests.workflow_run_id has no cascade; a request whose run goes has nothing left to resume.
        DELETE FROM registry.entitlement_requests WHERE workflow_run_id IN (SELECT id FROM registry.workflow_runs WHERE workflow_id = wf);
        -- A change run may hold seats or an offer; both name a run with no cascade, and the run is going.
        DELETE FROM registry.waitlist_entries WHERE workflow_run_id IN (SELECT id FROM registry.workflow_runs WHERE workflow_id = wf);
        DELETE FROM registry.holds          WHERE workflow_run_id IN (SELECT id FROM registry.workflow_runs WHERE workflow_id = wf);
        DELETE FROM registry.workflow_runs  WHERE workflow_id = wf;
        DELETE FROM registry.workflow_steps WHERE workflow_id = wf;
        DELETE FROM registry.workflows      WHERE id = wf;
    END LOOP;
END $$;

COMMIT;
