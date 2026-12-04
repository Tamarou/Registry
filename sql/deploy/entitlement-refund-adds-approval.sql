-- ABOUTME: Clears the stored entitlement-refund workflow, in registry only, so import rebuilds it with decide and await-approval.
-- ABOUTME: A refund now waits for an admin when its policy asks for approval; only an approved refund is sent.

-- Deploy registry:entitlement-refund-adds-approval to pg
-- requires: entitlement-change-adds-decide

BEGIN;

SET client_min_messages = 'warning';

-- Workflow::from_yaml returns an existing workflow untouched, so the stored
-- copy goes and `registry workflow import` writes the new shape. In-flight
-- runs go with it: a run at the old apply step would find no approval.
-- Registry only: a migration never overwrites a tenant's copy. A tenant's
-- old copy fails safe, since apply sends nothing without an approval, and
-- Registry is pre-alpha with no tenants running refunds.
DO $$
DECLARE
    wf uuid;
BEGIN
    FOR wf IN SELECT id FROM registry.workflows WHERE slug = 'entitlement-refund' LOOP
        -- entitlement_requests.workflow_run_id has no cascade; a request whose run goes has nothing left to resume.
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
