-- ABOUTME: Narrows the stored workflow-creation roles to admin in registry and every tenant schema.
-- ABOUTME: from_yaml never updates a stored workflow, and the gate reads each schema's own row.

-- Deploy registry:workflow-builder-admin-only to pg
-- requires: tenant-signup-review-label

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
        EXECUTE format($sql$UPDATE %I.workflows SET roles = ARRAY['admin'] WHERE slug = 'workflow-creation'$sql$, s);
    END LOOP;
END $$;

COMMIT;
