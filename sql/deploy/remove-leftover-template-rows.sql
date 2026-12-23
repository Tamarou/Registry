-- ABOUTME: Delete registry's 31 template rows whose pages were deleted or renamed; no code, template or workflow file names them.
-- ABOUTME: A row a registry workflow still uses is kept and named in a NOTICE. Tenant rows are not touched.

-- Deploy registry:remove-leftover-template-rows to pg
-- requires: self-offers-never-expire

BEGIN;

-- `template import registry` never deletes a row whose file is gone, so these
-- stayed, and every deploy's log names them. A stored workflow can outlive its
-- YAML, though: a row is in use when a step points to it, or when a workflow and
-- one of its steps have the slugs that make its name
-- (Registry::Controller::Workflows renders <workflow slug>/<step slug>).
DO $$
DECLARE
    leftover CONSTANT text[] := ARRAY[
        'admin-dashboard/pending_drop_requests',
        'admin-dashboard/pending_transfer_requests',
        'admin/billing/index',
        'admin/people/index',
        'admin_dashboard/index',
        'admin_dashboard/pending_drop_requests',
        'admin_dashboard/pending_transfer_requests',
        'admin_dashboard/program_overview',
        'admin_dashboard/recent_notifications',
        'admin_dashboard/todays_events',
        'admin_dashboard/waitlist_management',
        'brand/_footer',
        'child-reg-test/done',
        'child-reg-test/info',
        'home/_menu',
        'outcome-form',
        'parent-storefront-test/listing',
        'parent_dashboard/index',
        'platform/_nav',
        'platform/revenue',
        'platform/runbook',
        'platform/settings',
        'platform/tenants',
        'platform/usage',
        'registry/tenant-storefront-program-listing',
        'teacher/dashboard',
        'tenant-signup/payment',
        'tenant-signup/pricing',
        'test-classless-css',
        'test-workflow/step1',
        'test-workflow/step2'
    ];
    kept text;
BEGIN
    DELETE FROM registry.templates t
     WHERE t.name = ANY(leftover)
       AND NOT EXISTS (
           SELECT 1
             FROM registry.workflow_steps s
             JOIN registry.workflows w ON w.id = s.workflow_id
            WHERE s.template_id = t.id
               OR w.slug || '/' || s.slug = t.name
       );

    FOR kept IN SELECT name FROM registry.templates WHERE name = ANY(leftover) ORDER BY name
    LOOP
        RAISE NOTICE 'remove-leftover-template-rows: kept %, which a registry workflow still uses', kept;
    END LOOP;
END
$$;

COMMIT;
