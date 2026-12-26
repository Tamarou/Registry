-- ABOUTME: Deletes registry's template-editor workflow, its steps and runs, and its entry in each home menu, in registry and every tenant schema.
-- ABOUTME: A tenant's own workflow of that slug stays, with the menu entry that leads to it. No template row is deleted.

-- Deploy registry:retire-template-editor to pg
-- requires: remove-landing-page-row

BEGIN;

SET client_min_messages = 'warning';

-- The release still serving reads templates, so the editor's rows there stay.
-- Solo's set still lists run:template-editor, which grants nothing without the
-- workflow; the next Solo version leaves it out.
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

        -- A run that continues a deleted one has nothing left to continue.
        EXECUTE format($f$
            UPDATE %1$I.workflow_runs SET continuation_id = NULL
             WHERE continuation_id IN (SELECT r.id FROM %1$I.workflow_runs r JOIN %1$I.workflows w ON w.id = r.workflow_id
                                        WHERE w.slug = 'template-editor' AND w.authored_by = 'registry')
        $f$, s);
        EXECUTE format($f$
            DELETE FROM %1$I.workflow_runs r USING %1$I.workflows w
             WHERE w.id = r.workflow_id AND w.slug = 'template-editor' AND w.authored_by = 'registry'
        $f$, s);
        EXECUTE format($f$
            DELETE FROM %1$I.workflow_steps st USING %1$I.workflows w
             WHERE w.id = st.workflow_id AND w.slug = 'template-editor' AND w.authored_by = 'registry'
        $f$, s);
        EXECUTE format($f$
            DELETE FROM %1$I.workflows WHERE slug = 'template-editor' AND authored_by = 'registry'
        $f$, s);

        -- `workflow import` leaves an existing workflow alone, so a menu does not
        -- follow the YAML. A workflow still here is the tenant's own, and so is
        -- the entry that names it.
        EXECUTE format($f$
            UPDATE %1$I.workflow_steps st
               SET metadata = jsonb_set(st.metadata, '{menu}', (
                       SELECT coalesce(jsonb_agg(entry ORDER BY place), '[]'::jsonb)
                         FROM jsonb_array_elements(st.metadata -> 'menu') WITH ORDINALITY AS menu (entry, place)
                        WHERE entry ->> 'slug' IS DISTINCT FROM 'template-editor'))
             WHERE st.metadata -> 'menu' @> '[{"slug": "template-editor"}]'::jsonb
               AND NOT EXISTS (SELECT 1 FROM %1$I.workflows WHERE slug = 'template-editor')
        $f$, s);
    END LOOP;
END $$;

COMMIT;
