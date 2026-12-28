-- ABOUTME: Verify registry holds none of the 31 leftover template rows, except one a registry workflow still uses.
-- ABOUTME: Raises naming each unused one that remains, so a deploy that left one stops.

-- Verify registry:remove-leftover-template-rows on pg

BEGIN;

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
    unused text;
BEGIN
    SELECT string_agg(t.name, ', ' ORDER BY t.name) INTO unused
      FROM registry.templates t
     WHERE t.name = ANY(leftover)
       AND NOT EXISTS (
           SELECT 1
             FROM registry.workflow_steps s
             JOIN registry.workflows w ON w.id = s.workflow_id
            WHERE s.template_id = t.id
               OR w.slug || '/' || s.slug = t.name
       );
    IF unused IS NOT NULL THEN
        RAISE EXCEPTION 'remove-leftover-template-rows: registry still holds %', unused;
    END IF;
END
$$;

ROLLBACK;
