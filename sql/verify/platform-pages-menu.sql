-- ABOUTME: Verify the menu of the platform's home is no longer the default from before the page editor.
-- ABOUTME: A menu that was changed passes, because the deploy kept it, and so does a registry without the workflow.

-- Verify registry:platform-pages-menu on pg

BEGIN;

DO $$
BEGIN
    PERFORM 1 FROM registry.workflow_steps st JOIN registry.workflows w ON w.id = st.workflow_id
      WHERE w.slug = 'platform-dashboard' AND st.slug = w.first_step
        AND st.metadata = '{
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
        }'::jsonb;
    IF FOUND THEN
        RAISE EXCEPTION 'platform-pages-menu: registry.platform-dashboard has the old default menu, which has no entry for page-editor';
    END IF;
END $$;

ROLLBACK;
