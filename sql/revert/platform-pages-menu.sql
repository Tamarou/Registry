-- ABOUTME: Revert platform-pages-menu: the menu of the platform's home loses the page editor's entry where it is exactly the new default.
-- ABOUTME: A menu that the deploy kept, or that was changed since, stays as it is.

-- Revert registry:platform-pages-menu from pg

BEGIN;

UPDATE registry.workflow_steps st SET metadata = st.metadata #- '{menu,-1}'
  FROM registry.workflows w
 WHERE w.id = st.workflow_id AND w.slug = 'platform-dashboard' AND st.slug = w.first_step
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
           {"slug": "offer-publishing",  "label": "Payments", "group": "Platform tenant"},
           {"slug": "page-editor",       "label": "Pages",    "group": "Platform tenant"}
       ]
   }'::jsonb;

COMMIT;
