-- ABOUTME: tenant-storefront is the family home: its first step's metadata gets home_for, home_rank and the family menu, in registry and every tenant schema whose storefront it is.
-- ABOUTME: Only a first step still on today's default (no metadata) moves; a differing copy is kept and named in a NOTICE; a tenant serving another storefront is left alone.

-- Deploy registry:storefront-family-home to pg
-- requires: admin-dashboard-home

BEGIN;

-- No client_min_messages = warning here: the NOTICE naming each kept copy is
-- the deploy's report of what it skipped.

-- `workflow import` leaves an existing workflow alone, so the YAML's metadata
-- reaches no stored row; this writes the same value, which
-- t/database/storefront-family-home.t holds equal to workflows/tenant-storefront.yaml.
-- Today's default is no metadata: NULL, or an empty object. A schema without
-- the workflow, or without the tables, has nothing to move.
CREATE FUNCTION pg_temp.storefront_family_home() RETURNS jsonb LANGUAGE sql IMMUTABLE AS $f$
    SELECT $json${
        "home_for": ["parent", "student"],
        "home_rank": 10,
        "menu": [
            {"slug": "session-checkout",   "label": "Register for a program", "group": "Book"},
            {"slug": "in-studio-booking",  "label": "Book a class",           "group": "Book"},
            {"slug": "entitlement-change", "label": "Change a booking",       "group": "My bookings"},
            {"slug": "entitlement-refund", "label": "Drop a booking",         "group": "My bookings"}
        ]
    }$json$::jsonb
$f$;

-- registry keeps the row new tenants copy, though the platform serves
-- registry-storefront at /. A tenant serves registry-storefront only when an
-- operator installed it (provisioning never copies it) and left it enabled;
-- that tenant's storefront is another workflow, and its family home is set by
-- `registry home set`, not here.
DO $$
DECLARE
    s     name;
    other boolean;
    kept  record;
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
            UPDATE %1$I.workflow_steps st SET metadata = pg_temp.storefront_family_home()
              FROM %1$I.workflows w
             WHERE w.id = st.workflow_id AND w.slug = 'tenant-storefront' AND st.slug = w.first_step
               AND coalesce(st.metadata, '{}'::jsonb) = '{}'::jsonb
        $f$, s);
        FOR kept IN EXECUTE format($f$
            SELECT st.metadata FROM %1$I.workflow_steps st JOIN %1$I.workflows w ON w.id = st.workflow_id
             WHERE w.slug = 'tenant-storefront' AND st.slug = w.first_step
               AND st.metadata <> pg_temp.storefront_family_home()
        $f$, s)
        LOOP
            RAISE NOTICE 'storefront-family-home: kept %.tenant-storefront first-step metadata, which differs from the default', s;
        END LOOP;
    END LOOP;
END $$;

COMMIT;
