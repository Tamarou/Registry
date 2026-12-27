-- ABOUTME: Verify no schema holds registry's template-editor workflow, and no home menu lists it, in registry or any tenant schema.
-- ABOUTME: A tenant's own workflow of that slug passes, as does a menu entry beside it; a failure names the schema.

-- Verify registry:retire-template-editor on pg

BEGIN;

DO $$
DECLARE
    s     name;
    found boolean;
    home  text;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.workflows', s)) IS NULL
                   OR to_regclass(format('%I.workflow_steps', s)) IS NULL;
        EXECUTE format($f$
            SELECT EXISTS (SELECT 1 FROM %1$I.workflows WHERE slug = 'template-editor' AND authored_by = 'registry')
        $f$, s) INTO found;
        IF found THEN
            RAISE EXCEPTION 'retire-template-editor: % still holds the workflow', s;
        END IF;
        EXECUTE format($f$
            SELECT min(w.slug) FROM %1$I.workflow_steps st JOIN %1$I.workflows w ON w.id = st.workflow_id
             WHERE st.metadata -> 'menu' @> '[{"slug": "template-editor"}]'::jsonb
               AND NOT EXISTS (SELECT 1 FROM %1$I.workflows WHERE slug = 'template-editor')
        $f$, s) INTO home;
        IF home IS NOT NULL THEN
            RAISE EXCEPTION 'retire-template-editor: %.% still lists it in its menu', s, home;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
