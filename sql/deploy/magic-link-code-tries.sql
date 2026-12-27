-- ABOUTME: magic_link_tokens.code_tries counts the tries of the code in a sign-in mail, in registry and every tenant schema.
-- ABOUTME: Defaulted, so the release before this one goes on storing links without it.

-- Deploy registry:magic-link-code-tries to pg
-- requires: platform-pages-menu

BEGIN;

SET client_min_messages = 'warning';

-- The release still serving takes signups meanwhile. One that is still open has cloned a registry without this
-- column, and the loop below would not see its tenant. This waits for it, and holds the next until it is there.
LOCK TABLE registry.tenants IN SHARE ROW EXCLUSIVE MODE;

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
        EXECUTE format('ALTER TABLE %I.magic_link_tokens ADD COLUMN code_tries integer NOT NULL DEFAULT 0', s);
    END LOOP;
END $$;

COMMIT;
