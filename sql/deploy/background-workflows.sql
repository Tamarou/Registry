-- ABOUTME: attendance-check and entitlement-stripe-move are background: their first step's metadata gets background: true,
-- ABOUTME: merged into what is there, in registry and every tenant schema. The gate answers 404 to a browser for them.

-- Deploy registry:background-workflows to pg
-- requires: shell-precheck

BEGIN;

SET client_min_messages = 'warning';

-- `workflow import` leaves an existing workflow alone, so the YAML's flag
-- reaches no stored row; this writes the same flag, which
-- t/database/background-workflows.t holds equal to the YAML. Metadata that is
-- not a mapping becomes one. A schema without the workflows, or without the
-- tables, has nothing to mark.
DO $$
DECLARE
    s name;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.workflows', s)) IS NULL
                   OR to_regclass(format('%I.workflow_steps', s)) IS NULL;
        EXECUTE format($f$
            UPDATE %1$I.workflow_steps st
               SET metadata = (CASE WHEN jsonb_typeof(st.metadata) = 'object' THEN st.metadata ELSE '{}'::jsonb END)
                              || '{"background": true}'::jsonb
              FROM %1$I.workflows w
             WHERE w.id = st.workflow_id AND st.slug = w.first_step
               AND w.slug IN ('attendance-check', 'entitlement-stripe-move')
        $f$, s);
    END LOOP;
END $$;

COMMIT;
