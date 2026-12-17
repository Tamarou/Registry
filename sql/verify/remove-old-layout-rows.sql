-- ABOUTME: Verify registry holds no row for layouts/dashboard, default or teacher.
-- ABOUTME: Raises naming each one that remains, so a deploy that left one stops.

-- Verify registry:remove-old-layout-rows on pg

BEGIN;

DO $$
DECLARE
    left_over text;
BEGIN
    SELECT string_agg(name, ', ' ORDER BY name) INTO left_over
      FROM registry.templates
     WHERE name IN ('layouts/dashboard', 'layouts/default', 'layouts/teacher');
    IF left_over IS NOT NULL THEN
        RAISE EXCEPTION 'remove-old-layout-rows: registry still holds %', left_over;
    END IF;
END
$$;

ROLLBACK;
