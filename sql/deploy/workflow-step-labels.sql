-- ABOUTME: copy_workflow copies a step's label too, and the steps that have none get one, in registry and every tenant schema.
-- ABOUTME: A tenant's copy takes registry's label where it has none and the tenant has not changed that step.

-- Deploy registry:workflow-step-labels to pg
-- requires: workflow-plain-words

BEGIN;

SET client_min_messages = 'warning';

-- A signup that is still open has copied its workflows without the labels, and neither loop would see its schema. This
-- waits for it, and a signup that comes later waits for this.
LOCK TABLE registry.tenants IN SHARE ROW EXCLUSIVE MODE;

-- Otherwise unchanged from copy-workflow-without-templates. What it leaves out of a step on purpose: id, created_at and
-- updated_at are the new row's own, workflow_id and depends_on point at the copy's rows, and template_id is of no use,
-- because pages come from files.
CREATE OR REPLACE FUNCTION registry.copy_workflow(
    dest_schema text,
    workflow_id uuid,
    source_schema text DEFAULT 'registry'
) RETURNS void AS
$BODY$
DECLARE
    new_workflow_id uuid;
    old_step_id uuid;
    new_step_id uuid;
    v_first_step text;
BEGIN
    -- Check that source_schema exists
    PERFORM nspname
    FROM pg_namespace
    WHERE nspname = source_schema;
    IF NOT FOUND THEN
        RAISE NOTICE 'Source schema % does not exist!', source_schema;
        RETURN;
    END IF;

    -- Check that dest_schema exists.  Compare against the plain nspname value,
    -- not quote_ident(dest_schema): nspname stores the unquoted schema name
    -- ('user', not '"user"'), so wrapping in quote_ident causes the lookup to
    -- fail for reserved-word schema names, making the function silently return.
    PERFORM nspname
    FROM pg_namespace
    WHERE nspname = dest_schema;
    IF NOT FOUND THEN
        RAISE NOTICE 'Destination schema % does not exist!', dest_schema;
        RETURN;
    END IF;

    -- Get the workflow's first_step value
    EXECUTE 'SELECT first_step FROM ' || quote_ident(source_schema) || '.workflows WHERE id = ' || quote_literal(workflow_id)
    INTO v_first_step;

    IF v_first_step IS NULL THEN
        RAISE NOTICE 'Workflow % has no first_step defined', workflow_id;
    END IF;

    -- Copy the workflow
    EXECUTE 'INSERT INTO ' || quote_ident(dest_schema) || '.workflows (name, slug, description, first_step, roles, public, authored_by, requires_holding)
              SELECT name, slug, description, first_step, roles, public, authored_by, requires_holding
              FROM ' || quote_ident(source_schema) || '.workflows
              WHERE id = ' || quote_literal(workflow_id) || ' RETURNING id'
    INTO new_workflow_id;

    IF new_workflow_id IS NULL THEN
        RAISE NOTICE 'Workflow with ID % does not exist in source schema!', workflow_id;
        RETURN;
    END IF;

    -- Create a temporary table for mapping old to new step IDs
    CREATE TEMP TABLE old_to_new_step_ids (
        old_step_id uuid,
        new_step_id uuid
    );

    -- Track step slugs for verification
    CREATE TEMP TABLE step_slugs (
        step_id uuid,
        slug text
    );

    -- First, copy all workflow steps
    FOR old_step_id IN
        EXECUTE 'SELECT id FROM ' || quote_ident(source_schema) || '.workflow_steps
                 WHERE workflow_id = ' || quote_literal(workflow_id)
    LOOP
        -- Get the step slug
        DECLARE
            v_step_slug text;
        BEGIN
            EXECUTE 'SELECT slug FROM ' || quote_ident(source_schema) || '.workflow_steps WHERE id = ' || quote_literal(old_step_id)
            INTO v_step_slug;

            -- Copy the step
            EXECUTE 'INSERT INTO ' || quote_ident(dest_schema) || '.workflow_steps
                     (workflow_id, slug, description, label, metadata, class, outcome_definition_id)
                     SELECT ' || quote_literal(new_workflow_id) || ', slug, description, label, metadata, class, outcome_definition_id
                     FROM ' || quote_ident(source_schema) || '.workflow_steps
                     WHERE id = ' || quote_literal(old_step_id) || ' RETURNING id'
            INTO new_step_id;

            -- Store mapping and slug information
            INSERT INTO old_to_new_step_ids (old_step_id, new_step_id)
            VALUES (old_step_id, new_step_id);

            INSERT INTO step_slugs (step_id, slug)
            VALUES (new_step_id, v_step_slug);
        END;
    END LOOP;

    -- Update the depends_on relationships
    FOR old_step_id IN
        EXECUTE 'SELECT id FROM ' || quote_ident(source_schema) || '.workflow_steps
                 WHERE workflow_id = ' || quote_literal(workflow_id) || '
                 AND depends_on IS NOT NULL'
    LOOP
        EXECUTE 'UPDATE ' || quote_ident(dest_schema) || '.workflow_steps new_steps
                 SET depends_on = (
                     SELECT new_step_id
                     FROM old_to_new_step_ids
                     WHERE old_step_id = (
                         SELECT depends_on
                         FROM ' || quote_ident(source_schema) || '.workflow_steps
                         WHERE id = ' || quote_literal(old_step_id) || '
                     )
                 )
                 WHERE new_steps.id = (
                     SELECT new_step_id
                     FROM old_to_new_step_ids
                     WHERE old_step_id = ' || quote_literal(old_step_id) || '
                 )';
    END LOOP;

    -- Verify first_step exists and has a matching step
    DECLARE
        v_step_count integer;
    BEGIN
        IF v_first_step IS NOT NULL THEN
            EXECUTE 'SELECT COUNT(*) FROM ' || quote_ident(dest_schema) ||
                    '.workflow_steps WHERE workflow_id = $1 AND slug = $2'
            INTO v_step_count
            USING new_workflow_id, v_first_step;

            IF v_step_count = 0 THEN
                RAISE WARNING 'Workflow %: first_step slug "% has no matching step in destination schema', new_workflow_id, v_first_step;

                -- Create a default landing step if needed
                IF v_first_step = 'landing' THEN
                    EXECUTE 'INSERT INTO ' || quote_ident(dest_schema) || '.workflow_steps ' ||
                            '(workflow_id, slug, description) ' ||
                            'VALUES ($1, $2, $3) RETURNING id'
                    INTO new_step_id
                    USING new_workflow_id, 'landing', 'Default landing page';

                    RAISE NOTICE 'Created default landing step for workflow %', new_workflow_id;
                END IF;
            ELSE
                RAISE NOTICE 'Verified first_step % exists for workflow %', v_first_step, new_workflow_id;
            END IF;
        END IF;
    END;

    -- Clean up
    DROP TABLE old_to_new_step_ids;
    DROP TABLE step_slugs;

    RAISE NOTICE 'Workflow % copied to % schema with ID %', workflow_id, dest_schema, new_workflow_id;
END;
$BODY$
LANGUAGE plpgsql VOLATILE
COST 100;

-- Each tenant's schema holds a copy of registry's function, named without its schema.
DO $$
DECLARE
    s name;
BEGIN
    FOR s IN
        SELECT n.nspname FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
         WHERE p.proname = 'copy_workflow' AND n.nspname <> 'registry'
    LOOP
        EXECUTE replace(pg_get_functiondef('registry.copy_workflow(text, uuid, text)'::regprocedure),
                        'FUNCTION registry.', format('FUNCTION %I.', s));
    END LOOP;
END $$;

-- `workflow import` leaves a stored workflow alone, so the labels in the files reach no stored step.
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

UPDATE registry.workflow_steps st SET label = l.label
  FROM registry.workflows w, step_labels l
 WHERE w.id = st.workflow_id AND w.authored_by = 'registry' AND l.workflow = w.slug AND l.step = st.slug AND st.label IS NULL;

-- Every copy lost its labels, those of earlier releases too, so a tenant's come from registry's rows and not from the list.
DO $$
DECLARE
    s name;
BEGIN
    FOR s IN SELECT slug::name FROM registry.tenants WHERE slug != 'registry' LOOP
        CONTINUE WHEN to_regclass(format('%I.workflow_steps', s)) IS NULL;

        EXECUTE format($f$
            UPDATE %1$I.workflow_steps st SET label = r.label
              FROM %1$I.workflows w, registry.workflows rw, registry.workflow_steps r
             WHERE w.id = st.workflow_id AND w.authored_by = 'registry'
               AND rw.slug = w.slug AND rw.authored_by = 'registry' AND r.workflow_id = rw.id AND r.slug = st.slug
               AND st.label IS NULL AND r.label IS NOT NULL
               AND (st.description, st.class, st.metadata, st.outcome_definition_id)
                   IS NOT DISTINCT FROM (r.description, r.class, r.metadata, r.outcome_definition_id)
        $f$, s);
    END LOOP;
END $$;

-- What the verify checks, here as well: when a verify fails, sqitch reverts the change, and the labels would stay.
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

COMMIT;
