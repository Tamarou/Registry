-- ABOUTME: Delete registry's template row named index, the old landing page; no route, code, template or workflow file names it.
-- ABOUTME: A row a registry workflow step points to is kept and named in a NOTICE. Tenant rows are not touched.

-- Deploy registry:remove-landing-page-row to pg
-- requires: remove-leftover-template-rows

BEGIN;

-- `template import registry` never deletes a row whose file is gone. The release
-- still serving does not need this one: / renders <workflow slug>/<step slug>,
-- and the only code that rendered the bare name was a controller no route
-- reached. A stored step can still point to the row, by template_id alone: the
-- name has no workflow slug in it.
DO $$
BEGIN
    DELETE FROM registry.templates t
     WHERE t.name = 'index'
       AND NOT EXISTS (SELECT 1 FROM registry.workflow_steps s WHERE s.template_id = t.id);

    IF EXISTS (SELECT 1 FROM registry.templates WHERE name = 'index') THEN
        RAISE NOTICE 'remove-landing-page-row: kept index, which a registry workflow step still points to';
    END IF;
END
$$;

COMMIT;
