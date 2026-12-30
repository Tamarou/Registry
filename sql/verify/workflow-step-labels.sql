-- ABOUTME: Verify that copy_workflow copies labels in every schema, and that the listed steps have one in registry.
-- ABOUTME: And that no tenant's unchanged copy of a step lacks a label that registry's has.

-- Verify registry:workflow-step-labels on pg

BEGIN;

CREATE TEMPORARY TABLE step_labels (workflow text, step text, label text) ON COMMIT DROP;
INSERT INTO step_labels VALUES
    ('admin-dashboard', 'dashboard-overview', 'Dashboard'),
    ('attendance-check', 'process-tenants', 'Attendance'),
    ('attendance-check', 'check-missing-attendance', 'Missing attendance'),
    ('attendance-check', 'check-upcoming-events', 'Upcoming events'),
    ('entitlement-change', 'choose-target', 'Booking'),
    ('entitlement-change', 'choose-destination', 'Where to'),
    ('entitlement-change', 'decide', 'Cost'),
    ('entitlement-change', 'await-approval', 'Approval'),
    ('entitlement-change', 'hold-target', 'Hold'),
    ('entitlement-change', 'pay', 'Payment'),
    ('entitlement-change', 'complete-change', 'Move'),
    ('entitlement-change', 'done', 'Done'),
    ('entitlement-decision', 'open', 'Requests'),
    ('entitlement-decision', 'decide', 'Decision'),
    ('entitlement-decision', 'done', 'Done'),
    ('entitlement-refund', 'choose', 'Booking'),
    ('entitlement-refund', 'decide', 'Refund terms'),
    ('entitlement-refund', 'await-approval', 'Approval'),
    ('entitlement-refund', 'apply', 'Refund'),
    ('entitlement-refund', 'done', 'Done'),
    ('entitlement-stripe-move', 'apply-refund', 'Refund'),
    ('entitlement-stripe-move', 'apply-dispute', 'Dispute'),
    ('location-management', 'list-or-create', 'Location'),
    ('location-management', 'location-details', 'Details'),
    ('location-management', 'select-contact', 'Contact'),
    ('location-management', 'complete', 'Done'),
    ('program-creation', 'program-type-selection', 'Program type'),
    ('program-creation', 'curriculum-details', 'About the program'),
    ('program-creation', 'requirements-and-patterns', 'Ages and schedule'),
    ('program-creation', 'review-and-create', 'Review'),
    ('program-creation', 'complete', 'Done'),
    ('program-location-assignment', 'select-program', 'Program'),
    ('program-location-assignment', 'choose-locations', 'Locations'),
    ('program-location-assignment', 'configure-location', 'Details'),
    ('program-location-assignment', 'generate-events', 'Sessions'),
    ('program-location-assignment', 'complete', 'Done'),
    ('program-setup', 'overview', 'Checklist'),
    ('program-type-management', 'list-or-create', 'Program type'),
    ('program-type-management', 'type-details', 'Details'),
    ('program-type-management', 'complete', 'Done'),
    ('registry-storefront', 'landing', 'Welcome'),
    ('tenant-storefront', 'program-listing', 'Programs');

DO $$
DECLARE
    s     name;
    found text;
BEGIN
    -- Fails when registry has none.
    PERFORM 'registry.copy_workflow(text, uuid, text)'::regprocedure;

    SELECT min(n.nspname) INTO found FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE p.proname = 'copy_workflow' AND p.prosrc NOT LIKE '%slug, description, label, metadata%';
    IF found IS NOT NULL THEN
        RAISE EXCEPTION 'workflow-step-labels: %.copy_workflow drops the labels', found;
    END IF;

    SELECT min(w.slug || '/' || st.slug) INTO found
      FROM registry.workflow_steps st JOIN registry.workflows w ON w.id = st.workflow_id
      JOIN step_labels l ON l.workflow = w.slug AND l.step = st.slug
     WHERE w.authored_by = 'registry' AND st.label IS NULL;
    IF found IS NOT NULL THEN
        RAISE EXCEPTION 'workflow-step-labels: registry has no label for %', found;
    END IF;

    FOR s IN SELECT slug::name FROM registry.tenants WHERE slug != 'registry' LOOP
        CONTINUE WHEN to_regclass(format('%I.workflow_steps', s)) IS NULL;

        EXECUTE format($f$
            SELECT min(w.slug || '/' || st.slug)
              FROM %1$I.workflow_steps st JOIN %1$I.workflows w ON w.id = st.workflow_id
              JOIN registry.workflows rw ON rw.slug = w.slug AND rw.authored_by = 'registry'
              JOIN registry.workflow_steps r ON r.workflow_id = rw.id AND r.slug = st.slug
             WHERE w.authored_by = 'registry' AND st.label IS NULL AND r.label IS NOT NULL
               AND (st.description, st.class, st.metadata, st.outcome_definition_id)
                   IS NOT DISTINCT FROM (r.description, r.class, r.metadata, r.outcome_definition_id)
        $f$, s) INTO found;
        IF found IS NOT NULL THEN
            RAISE EXCEPTION 'workflow-step-labels: % has no label for its unchanged copy of %', s, found;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
