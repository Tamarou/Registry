-- ABOUTME: Verify every schema's attendance-check and entitlement-stripe-move first step has background: true in its metadata.
-- ABOUTME: A first step without the JSON true there fails, naming the schema; a schema without the workflows or the tables passes.

-- Verify registry:background-workflows on pg

BEGIN;

DO $$
DECLARE
    s    name;
    lost text;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.workflows', s)) IS NULL
                   OR to_regclass(format('%I.workflow_steps', s)) IS NULL;
        EXECUTE format($f$
            SELECT min(w.slug) FROM %1$I.workflows w
              JOIN %1$I.workflow_steps st ON st.workflow_id = w.id AND st.slug = w.first_step
             WHERE w.slug IN ('attendance-check', 'entitlement-stripe-move')
               AND (st.metadata -> 'background') IS DISTINCT FROM 'true'::jsonb
        $f$, s) INTO lost;
        IF lost IS NOT NULL THEN
            RAISE EXCEPTION 'background-workflows: %.% first step is not marked background', s, lost;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
