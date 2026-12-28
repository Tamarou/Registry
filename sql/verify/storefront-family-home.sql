-- ABOUTME: Verify every schema whose storefront is tenant-storefront carries metadata on its first step: the deployed family home, or a copy the deploy kept.
-- ABOUTME: A first step left on no metadata fails; a tenant serving registry-storefront, or a schema without the workflow or the tables, passes.

-- Verify registry:storefront-family-home on pg

BEGIN;

-- The deploy skipped exactly the copies whose metadata was not empty and the
-- tenants serving another storefront, so any other schema whose first step has
-- no metadata now is one the deploy did not reach.
DO $$
DECLARE
    s     name;
    other boolean;
    empty boolean;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.workflows', s)) IS NULL
                   OR to_regclass(format('%I.workflow_steps', s)) IS NULL;
        IF s <> 'registry' THEN
            EXECUTE format($f$
                SELECT EXISTS (SELECT 1 FROM %1$I.workflows WHERE slug = 'registry-storefront' AND disabled_at IS NULL)
            $f$, s) INTO other;
            CONTINUE WHEN other;
        END IF;
        EXECUTE format($f$
            SELECT EXISTS (SELECT 1 FROM %1$I.workflow_steps st JOIN %1$I.workflows w ON w.id = st.workflow_id
                            WHERE w.slug = 'tenant-storefront' AND st.slug = w.first_step
                              AND coalesce(st.metadata, '{}'::jsonb) = '{}'::jsonb)
        $f$, s) INTO empty;
        IF empty THEN
            RAISE EXCEPTION 'storefront-family-home: %.tenant-storefront first step has no home metadata', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
