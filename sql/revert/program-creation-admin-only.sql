-- ABOUTME: program-creation admits admin and staff again where it admits admin alone, in registry and every tenant schema.
-- ABOUTME: A copy edited to any other roles is left as it is.

-- Revert registry:program-creation-admin-only from pg

BEGIN;

SET client_min_messages = 'warning';

DO $$
DECLARE
    s name;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.workflows', s)) IS NULL;
        EXECUTE format($f$
            UPDATE %1$I.workflows SET roles = ARRAY['admin','staff']
             WHERE slug = 'program-creation' AND roles = ARRAY['admin']
        $f$, s);
    END LOOP;
END $$;

COMMIT;
