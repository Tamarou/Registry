-- ABOUTME: Removes a location-management workflow stored before its YAML grew to four steps (one CreateLocationWithAddress step), in every schema.
-- ABOUTME: `workflow import`, which runs after the schema deploy, then creates it afresh from workflows/location-management.yaml.

-- Deploy registry:rebuild-stale-location-management to pg
-- requires: drop-stale-admin-task-selection

BEGIN;

SET client_min_messages = 'warning';

-- `workflow import` leaves an existing workflow alone, so production kept the
-- one-step location-management after its YAML became LocationList ->
-- LocationDetails -> LocationContact -> complete. retire-stale-workflows refuses
-- while a kept workflow uses CreateLocationWithAddress. Removing the stale copy
-- lets that change deploy and lets import rebuild the workflow from its YAML.
-- Run rights name the workflow by slug, so they hold across the rebuild.
DO $$
DECLARE
    s name;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.workflows', s)) IS NULL;

        EXECUTE format($f$
            CREATE TEMPORARY TABLE stale_location ON COMMIT DROP AS
            SELECT w.id FROM %1$I.workflows w
             WHERE w.slug = 'location-management'
               AND EXISTS (SELECT 1 FROM %1$I.workflow_steps st
                            WHERE st.workflow_id = w.id
                              AND st.class = 'Registry::DAO::WorkflowSteps::CreateLocationWithAddress')
        $f$, s);
        EXECUTE format($f$
            UPDATE %1$I.workflow_runs SET continuation_id = NULL
             WHERE continuation_id IN (SELECT r.id FROM %1$I.workflow_runs r WHERE r.workflow_id IN (SELECT id FROM stale_location))
        $f$, s);
        EXECUTE format($f$DELETE FROM %1$I.workflow_runs  WHERE workflow_id IN (SELECT id FROM stale_location)$f$, s);
        EXECUTE format($f$DELETE FROM %1$I.workflow_steps WHERE workflow_id IN (SELECT id FROM stale_location)$f$, s);
        EXECUTE format($f$DELETE FROM %1$I.workflows      WHERE id          IN (SELECT id FROM stale_location)$f$, s);
        DROP TABLE stale_location;
    END LOOP;
END $$;

COMMIT;
