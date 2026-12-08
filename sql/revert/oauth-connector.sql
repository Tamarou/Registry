-- ABOUTME: Drops the OAuth client, code and token tables from registry and every tenant schema.
-- ABOUTME: Connected apps must sign in again after a revert; nothing else refers to these tables.

-- Revert registry:oauth-connector from pg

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
        CONTINUE WHEN to_regclass(format('%I.oauth_clients', s)) IS NULL;
        EXECUTE format('DROP TABLE %I.oauth_tokens', s);
        EXECUTE format('DROP TABLE %I.oauth_authorization_codes', s);
        EXECUTE format('DROP TABLE %I.oauth_clients', s);
    END LOOP;
END $$;

COMMIT;
