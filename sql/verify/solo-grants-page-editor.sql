-- ABOUTME: Verify Solo v7 is published (a later Solo version may supersede it) with the page editor's right and not the template editor's.
-- ABOUTME: Also fails while anyone still holds v6 in effect, or while an admin-dashboard menu is the default from before the page editor.

-- Verify registry:solo-grants-page-editor on pg

BEGIN;

DO $$
DECLARE
    holders text;
    s       name;
    old     boolean;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM registry.offer_versions
                    WHERE id = md5('solo-grants-page-editor/version')::uuid AND published_at IS NOT NULL)
    OR NOT EXISTS (SELECT 1 FROM registry.offer_versions
                    WHERE id = md5('retire-stale-workflows/version')::uuid AND superseded_at IS NOT NULL)
    THEN
        RAISE EXCEPTION 'solo-grants-page-editor: Solo v7 is not published, or Solo v6 is not superseded';
    END IF;
    IF (SELECT array_agg(r.name) FROM registry.offer_version_resources o JOIN registry.resources r ON r.id = o.resource_id
         WHERE o.offer_version_id = md5('solo-grants-page-editor/version')::uuid
           AND r.name IN ('run:page-editor', 'run:template-editor')) IS DISTINCT FROM ARRAY['run:page-editor']
    THEN
        RAISE EXCEPTION 'solo-grants-page-editor: Solo v7 must list run:page-editor, and not run:template-editor';
    END IF;

    -- One whose time is over was not moved.
    SELECT string_agg(DISTINCT coalesce(t.slug, coalesce(e.holder_user_id, e.holder_family_member_id)::text), ', ')
      INTO holders
      FROM registry.entitlements e LEFT JOIN registry.tenants t ON t.id = e.holder_tenant_id
     WHERE e.offer_version_id = md5('retire-stale-workflows/version')::uuid AND e.state = 'active'
       AND (upper_inf(e.in_effect) OR upper(e.in_effect) > now());
    IF holders IS NOT NULL THEN
        RAISE EXCEPTION 'solo-grants-page-editor: [%] still hold Solo v6', holders;
    END IF;

    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.workflows', s)) IS NULL
                   OR to_regclass(format('%I.workflow_steps', s)) IS NULL;
        EXECUTE format($f$
            SELECT EXISTS (SELECT 1 FROM %1$I.workflow_steps st JOIN %1$I.workflows w ON w.id = st.workflow_id
                            WHERE w.slug = 'admin-dashboard' AND st.slug = w.first_step AND st.metadata = $1)
        $f$, s) INTO old USING '{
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
                {"slug": "entitlement-decision",  "label": "Requests",        "group": "Money"}
            ]
        }'::jsonb;
        IF old THEN
            RAISE EXCEPTION 'solo-grants-page-editor: %.admin-dashboard has the old default menu, which has no entry for page-editor', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
