-- ABOUTME: program-creation is admin only: its stored roles narrow from [admin, staff] to [admin], in registry and every tenant schema.
-- ABOUTME: Only a row still on the old default moves; a copy edited to other roles is kept and named in a NOTICE.

-- Deploy registry:program-creation-admin-only to pg
-- requires: remove-old-layout-rows

BEGIN;

-- No client_min_messages = warning here: the NOTICE naming each kept edit is
-- the deploy's report of what it skipped.

-- `workflow import` leaves an existing workflow alone, so the YAML's roles
-- reach no stored row. The old default is admin and staff in either order. A
-- schema without the workflow, or without the table, has nothing to move.
DO $$
DECLARE
    s    name;
    kept record;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.workflows', s)) IS NULL;
        EXECUTE format($f$
            UPDATE %1$I.workflows SET roles = ARRAY['admin']
             WHERE slug = 'program-creation'
               AND roles @> ARRAY['admin','staff'] AND roles <@ ARRAY['admin','staff']
        $f$, s);
        FOR kept IN EXECUTE format($f$
            SELECT roles FROM %1$I.workflows
             WHERE slug = 'program-creation' AND roles IS DISTINCT FROM ARRAY['admin']
        $f$, s)
        LOOP
            RAISE NOTICE 'program-creation-admin-only: kept %.program-creation roles %, edited from the default', s, kept.roles;
        END LOOP;
    END LOOP;
END $$;

COMMIT;
