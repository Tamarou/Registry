-- ABOUTME: Verify registry holds no template row named index, except one a registry workflow step points to.
-- ABOUTME: Raises naming an unused one that remains, so a deploy that left it stops.

-- Verify registry:remove-landing-page-row on pg

BEGIN;

DO $$
BEGIN
    IF EXISTS (
        SELECT 1
          FROM registry.templates t
         WHERE t.name = 'index'
           AND NOT EXISTS (SELECT 1 FROM registry.workflow_steps s WHERE s.template_id = t.id)
    ) THEN
        RAISE EXCEPTION 'remove-landing-page-row: registry still holds index';
    END IF;
END
$$;

ROLLBACK;
