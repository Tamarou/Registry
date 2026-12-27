-- ABOUTME: Drops magic_link_tokens.code_tries from registry and every tenant schema, including tenants
-- ABOUTME: clone_schema provisioned since deploy.

-- Revert registry:magic-link-code-tries from pg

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
        CONTINUE WHEN to_regclass(format('%I.magic_link_tokens', s)) IS NULL;
        EXECUTE format('ALTER TABLE %I.magic_link_tokens DROP COLUMN IF EXISTS code_tries', s);
    END LOOP;
END $$;

COMMIT;
