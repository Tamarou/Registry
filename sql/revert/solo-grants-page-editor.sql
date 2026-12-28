-- ABOUTME: Revert solo-grants-page-editor: removes Solo v7, so v6 is current again, and Pages from each admin-dashboard menu that is the new default.
-- ABOUTME: Refuses while anyone holds v7: a moved holder's ended v6 entitlement cannot be reopened.

-- Revert registry:solo-grants-page-editor from pg

BEGIN;

SET client_min_messages = 'warning';

DO $$
DECLARE
    holders text;
BEGIN
    SELECT string_agg(DISTINCT coalesce(t.slug, coalesce(e.holder_user_id, e.holder_family_member_id)::text), ', ')
      INTO holders
      FROM registry.entitlements e LEFT JOIN registry.tenants t ON t.id = e.holder_tenant_id
     WHERE e.offer_version_id = md5('solo-grants-page-editor/version')::uuid;
    IF holders IS NOT NULL THEN
        RAISE EXCEPTION 'cannot revert solo-grants-page-editor: [%] hold Solo v7', holders;
    END IF;
END $$;

-- Published versions are append-only and superseding happens once; this
-- change's own rows are the exception, undone while the guard is lifted.
-- The meters, the payment plans and the set go with the version.
ALTER TABLE registry.offer_versions DISABLE TRIGGER offer_versions_immutable;
DELETE FROM registry.offer_versions WHERE id = md5('solo-grants-page-editor/version')::uuid;
UPDATE registry.offer_versions SET superseded_at = NULL WHERE id = md5('retire-stale-workflows/version')::uuid;
ALTER TABLE registry.offer_versions ENABLE TRIGGER offer_versions_immutable;

-- Only the resource that the deploy made, and only while nothing else sells it. The import may do so by now.
DELETE FROM registry.resources r
 WHERE r.id = md5('solo-grants-page-editor/resource')::uuid
   AND NOT EXISTS (SELECT 1 FROM registry.offer_versions v WHERE v.resource_id = r.id)
   AND NOT EXISTS (SELECT 1 FROM registry.offer_version_resources s WHERE s.resource_id = r.id);

-- A menu that the deploy kept, or that was changed since, stays as it is.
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
            UPDATE %1$I.workflow_steps st SET metadata = st.metadata #- '{menu,-1}'
              FROM %1$I.workflows w
             WHERE w.id = st.workflow_id AND w.slug = 'admin-dashboard' AND st.slug = w.first_step
               AND st.metadata = $1
        $f$, s) USING '{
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
                {"slug": "page-editor",           "label": "Pages",           "group": "Site"}
            ]
        }'::jsonb;
    END LOOP;
END $$;

COMMIT;
