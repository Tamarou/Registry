-- ABOUTME: Verify registry and every tenant schema with workflow_runs has workflow_run_steps, with its columns, its indexes
-- ABOUTME: and its key to the runs of the same schema. Fails naming the schema and what it lacks.

-- Verify registry:workflow-run-steps on pg

BEGIN;

DO $$
DECLARE
    s       name;
    i       text;
    missing text;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.workflow_runs', s)) IS NULL;

        IF to_regclass(format('%I.workflow_run_steps', s)) IS NULL THEN
            RAISE EXCEPTION 'schema % lacks the table workflow_run_steps', s;
        END IF;

        SELECT string_agg(c, ', ') INTO missing
          FROM unnest(ARRAY['id', 'run_id', 'step', 'processed_at', 'person_id', 'client_id', 'job', 'outcome']) c
         WHERE NOT EXISTS (SELECT 1 FROM pg_attribute a
                            WHERE a.attrelid = to_regclass(format('%I.workflow_run_steps', s)) AND a.attname = c AND NOT a.attisdropped);
        IF missing IS NOT NULL THEN
            RAISE EXCEPTION 'workflow_run_steps in schema % lacks the column(s) %', s, missing;
        END IF;

        FOREACH i IN ARRAY ARRAY['workflow_run_steps_run_id_processed_at_idx', 'workflow_run_steps_client_id_person_id_processed_at_idx'] LOOP
            IF to_regclass(format('%I.%I', s, i)) IS NULL THEN
                RAISE EXCEPTION 'workflow_run_steps in schema % lacks its index %', s, i;
            END IF;
        END LOOP;

        IF NOT EXISTS (SELECT 1 FROM pg_constraint
                        WHERE conrelid = to_regclass(format('%I.workflow_run_steps', s)) AND contype = 'f'
                          AND confrelid = to_regclass(format('%I.workflow_runs', s)) AND confdeltype = 'c') THEN
            RAISE EXCEPTION 'workflow_run_steps in schema % has no key to the runs of that schema that deletes with them', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
