-- ABOUTME: The menu of the platform's home, platform-dashboard, gets an entry for the page editor, last. Only registry has that home.
-- ABOUTME: Only a first step whose metadata is still the default is changed; another is kept and named in a NOTICE that says how to add the entry.

-- Deploy registry:platform-pages-menu to pg
-- requires: theme-pages

BEGIN;

-- No client_min_messages = warning here: the NOTICE is the deploy's report of the menu it kept.

-- `workflow import` leaves an existing workflow alone, so the YAML's menu reaches no stored row. Where the
-- workflow is not there yet, its import brings the entry. The menu may name page-editor before that is
-- imported, because the menu shows only what the viewer may start.
DO $$
DECLARE
    entry       constant jsonb := '{"slug": "page-editor", "label": "Pages", "group": "Platform tenant"}';
    old_default constant jsonb := '{
        "home_for": ["admin"],
        "home_rank": 0,
        "menu": [
            {"slug": "platform-tenants",  "label": "Tenants",  "group": "Platform"},
            {"slug": "platform-revenue",  "label": "Revenue",  "group": "Platform"},
            {"slug": "platform-usage",    "label": "Usage",    "group": "Platform"},
            {"slug": "platform-runbook",  "label": "Runbook",  "group": "Platform"},
            {"slug": "platform-settings", "label": "Settings", "group": "Platform"},
            {"slug": "user-creation",     "label": "People",   "group": "Platform tenant"},
            {"slug": "offer-publishing",  "label": "Payments", "group": "Platform tenant"}
        ]
    }';
BEGIN
    UPDATE registry.workflow_steps st SET metadata = jsonb_insert(st.metadata, '{menu,-1}', entry, true)
      FROM registry.workflows w
     WHERE w.id = st.workflow_id AND w.slug = 'platform-dashboard' AND st.slug = w.first_step
       AND st.metadata = old_default;

    PERFORM 1 FROM registry.workflow_steps st JOIN registry.workflows w ON w.id = st.workflow_id
      WHERE w.slug = 'platform-dashboard' AND st.slug = w.first_step
        AND (st.metadata -> 'menu' @> '[{"slug": "page-editor"}]') IS NOT TRUE;
    IF FOUND THEN
        RAISE NOTICE 'platform-pages-menu: kept registry.platform-dashboard, whose home differs from the default. To add the page editor to its menu once this release runs, save what `registry home show registry platform-dashboard` prints, add { "slug": "page-editor", "label": "Pages", "group": "Platform tenant" } to its "menu", and run `registry home set registry platform-dashboard <file>`';
    END IF;
END $$;

COMMIT;
