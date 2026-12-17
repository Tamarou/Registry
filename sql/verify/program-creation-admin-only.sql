-- ABOUTME: Verify no schema's program-creation still admits admin and staff: each admits admin alone or a tenant's own roles.
-- ABOUTME: A schema without the workflow, or without the table, passes.

-- Verify registry:program-creation-admin-only on pg

BEGIN;

DO $$
DECLARE
    s     name;
    stale boolean;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.workflows', s)) IS NULL;
        EXECUTE format($f$
            SELECT EXISTS (SELECT 1 FROM %1$I.workflows
                            WHERE slug = 'program-creation'
                              AND roles @> ARRAY['admin','staff'] AND roles <@ ARRAY['admin','staff'])
        $f$, s) INTO stale;
        IF stale THEN
            RAISE EXCEPTION 'program-creation-admin-only: %.program-creation still admits admin and staff', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
