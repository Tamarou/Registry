-- ABOUTME: workflow_run_steps holds one row for each time a step of a run is processed, in registry and every tenant schema.
-- ABOUTME: Who did it, through which app or job, and how it ended. The answers are in the run and are not kept here.

-- Deploy registry:workflow-run-steps to pg
-- requires: solo-grants-page-editor

BEGIN;

SET client_min_messages = 'warning';

-- A signup writes its run in registry first and locks registry.tenants after that. The key below needs this lock on
-- the runs, so it is taken in the same order: with the tenants first, the two would wait for each other and one would
-- die. The runs of a tenant's schema need none here: no transaction that writes one goes on to write registry's
-- tenants or runs, or the runs of another tenant.
LOCK TABLE registry.workflow_runs IN SHARE ROW EXCLUSIVE MODE;

-- The release still serving takes signups meanwhile. One that is still open has cloned a registry without this
-- table, and the loop below would not see its tenant. This waits for it, and holds the next until it is there.
LOCK TABLE registry.tenants IN SHARE ROW EXCLUSIVE MODE;

DO $$
DECLARE
    s name;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.workflow_runs', s)) IS NULL;

        -- step is the slug, because migrations delete rows of workflow_steps. person_id has no foreign key: an
        -- operator who acts for a tenant is not in its users. client_id is an app's in registry.oauth_clients, and
        -- has none either: the record outlives the app.
        EXECUTE format($f$
            CREATE TABLE %1$I.workflow_run_steps (
                id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
                run_id       uuid NOT NULL REFERENCES %1$I.workflow_runs (id) ON DELETE CASCADE,
                step         text NOT NULL,
                processed_at timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
                person_id    uuid,
                client_id    uuid,
                job          text,
                outcome      text NOT NULL CHECK (outcome IN ('moved', 'stayed', 'refused', 'failed'))
            )
        $f$, s);
        -- With the default names, as clone_schema's LIKE ... INCLUDING ALL gives, so every schema names them alike.
        EXECUTE format('CREATE INDEX ON %I.workflow_run_steps (run_id, processed_at)', s);
        EXECUTE format('CREATE INDEX ON %I.workflow_run_steps (client_id, person_id, processed_at DESC) WHERE client_id IS NOT NULL', s);
    END LOOP;
END $$;

COMMIT;
