-- ABOUTME: An index on the person that the data of a run names, with when the run began, so that a person's unfinished runs are found.
-- ABOUTME: In registry and every tenant schema; new tenants get it through clone_schema.

-- Deploy registry:workflow-runs-starter-index to pg
-- requires: workflow-plain-words

BEGIN;

SET client_min_messages = 'warning';

-- A signup writes its run in registry first and locks registry.tenants after that. The index needs this lock on the
-- runs, so it is taken in the same order: with the tenants first, the two would wait for each other and one would die.
LOCK TABLE registry.workflow_runs IN SHARE ROW EXCLUSIVE MODE;

-- The release still serving takes signups meanwhile. One that is still open has cloned a registry without this
-- index, and the loop below would not see its tenant. This waits for it, and holds the next until it is there.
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

        -- With the default name, as clone_schema's LIKE ... INCLUDING ALL gives, so every schema names it alike.
        EXECUTE format('CREATE INDEX ON %I.workflow_runs ((data->''user''->>''id''), created_at DESC)', s);
    END LOOP;
END $$;

COMMIT;
