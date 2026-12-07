-- ABOUTME: Verify every schema with users has the OAuth client, code and token tables.
-- ABOUTME: Without them a connected app could not register or hold a token in that studio.

-- Verify registry:oauth-connector on pg

BEGIN;

DO $$
DECLARE
    s name;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.users', s)) IS NULL;
        IF to_regclass(format('%I.oauth_clients', s)) IS NULL
           OR to_regclass(format('%I.oauth_authorization_codes', s)) IS NULL
           OR to_regclass(format('%I.oauth_tokens', s)) IS NULL
        THEN
            RAISE EXCEPTION 'schema % lacks the OAuth tables', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
