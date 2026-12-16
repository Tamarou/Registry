-- ABOUTME: admin-dashboard is the admin and staff home: its first step's metadata gets home_for, home_rank and the menu, in registry and every tenant schema.
-- ABOUTME: Only a first step still on today's default (no metadata) moves; a copy whose metadata differs is kept and named in a NOTICE.

-- Deploy registry:admin-dashboard-home to pg
-- requires: homes-precheck

BEGIN;

-- No client_min_messages = warning here: the NOTICE naming each kept copy is
-- the deploy's report of what it skipped.

-- `workflow import` leaves an existing workflow alone, so the YAML's metadata
-- reaches no stored row; this writes the same value, which
-- t/database/admin-dashboard-home.t holds equal to workflows/admin-dashboard.yml.
-- Today's default is no metadata: NULL, or an empty object. A schema without
-- the workflow, or without the tables, has nothing to move.
CREATE FUNCTION pg_temp.admin_dashboard_home() RETURNS jsonb LANGUAGE sql IMMUTABLE AS $f$
    SELECT $json${
        "home_for": ["admin", "staff"],
        "home_rank": 10,
        "menu": [
            {"slug": "in-studio-day-view",    "label": "Day view",        "group": "Today"},
            {"slug": "makeup-booking",        "label": "Make-up booking", "group": "Today"},
            {"slug": "program-setup",         "label": "Program setup",   "group": "Programs"},
            {"slug": "in-studio-class-setup", "label": "Class setup",     "group": "Programs"},
            {"slug": "in-studio-schedule",    "label": "Class schedule",  "group": "Programs"},
            {"slug": "location-management",   "label": "Locations",       "group": "Programs"},
            {"slug": "user-creation",         "label": "People",          "group": "People"},
            {"slug": "offer-publishing",      "label": "Payments",        "group": "Money"},
            {"slug": "entitlement-decision",  "label": "Requests",        "group": "Money"},
            {"slug": "template-editor",       "label": "Templates",       "group": "Site"}
        ]
    }$json$::jsonb
$f$;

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
        CONTINUE WHEN to_regclass(format('%I.workflows', s)) IS NULL
                   OR to_regclass(format('%I.workflow_steps', s)) IS NULL;
        EXECUTE format($f$
            UPDATE %1$I.workflow_steps st SET metadata = pg_temp.admin_dashboard_home()
              FROM %1$I.workflows w
             WHERE w.id = st.workflow_id AND w.slug = 'admin-dashboard' AND st.slug = w.first_step
               AND coalesce(st.metadata, '{}'::jsonb) = '{}'::jsonb
        $f$, s);
        FOR kept IN EXECUTE format($f$
            SELECT st.metadata FROM %1$I.workflow_steps st JOIN %1$I.workflows w ON w.id = st.workflow_id
             WHERE w.slug = 'admin-dashboard' AND st.slug = w.first_step
               AND st.metadata <> pg_temp.admin_dashboard_home()
        $f$, s)
        LOOP
            RAISE NOTICE 'admin-dashboard-home: kept %.admin-dashboard first-step metadata, which differs from the default', s;
        END LOOP;
    END LOOP;
END $$;

COMMIT;
