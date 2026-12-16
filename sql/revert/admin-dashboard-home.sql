-- ABOUTME: admin-dashboard's first step returns to no metadata where it holds exactly the deployed home, in registry and every tenant schema.
-- ABOUTME: A copy skipped at deploy, or edited since (an operator's menu), differs from the deployed home and is left as it is.

-- Revert registry:admin-dashboard-home from pg

BEGIN;

SET client_min_messages = 'warning';

-- The value the deploy wrote, repeated here so the revert matches only it.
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
            UPDATE %1$I.workflow_steps st SET metadata = NULL
              FROM %1$I.workflows w
             WHERE w.id = st.workflow_id AND w.slug = 'admin-dashboard' AND st.slug = w.first_step
               AND st.metadata = pg_temp.admin_dashboard_home()
        $f$, s);
    END LOOP;
END $$;

COMMIT;
