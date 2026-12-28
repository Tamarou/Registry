-- ABOUTME: attendance-check's and entitlement-stripe-move's first step lose the background key, in registry and every tenant schema.
-- ABOUTME: Every other metadata key stays; metadata left empty goes back to NULL, as it was before the deploy.

-- Revert registry:background-workflows from pg

BEGIN;

SET client_min_messages = 'warning';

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
            UPDATE %1$I.workflow_steps st SET metadata = NULLIF(st.metadata - 'background', '{}'::jsonb)
              FROM %1$I.workflows w
             WHERE w.id = st.workflow_id AND st.slug = w.first_step
               AND w.slug IN ('attendance-check', 'entitlement-stripe-move')
               AND jsonb_typeof(st.metadata) = 'object' AND st.metadata ? 'background'
        $f$, s);
    END LOOP;
END $$;

COMMIT;
