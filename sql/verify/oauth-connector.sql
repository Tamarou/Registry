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
        IF to_regclass(format('%I.oauth_tokens_grant_id_idx', s)) IS NULL
           OR to_regclass(format('%I.oauth_tokens_user_id_idx', s)) IS NULL
        THEN
            RAISE EXCEPTION 'schema % lacks the OAuth token indexes', s;
        END IF;
        IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE contype = 'c'
                        AND conrelid = to_regclass(format('%I.oauth_tokens', s))
                        AND pg_get_constraintdef(oid) LIKE '%rotated_at IS NULL%')
           OR NOT EXISTS (SELECT 1 FROM pg_constraint WHERE contype = 'c'
                        AND conrelid = to_regclass(format('%I.oauth_clients', s))
                        AND pg_get_constraintdef(oid) LIKE '%2000%')
           OR NOT EXISTS (SELECT 1 FROM pg_constraint WHERE contype = 'u'
                        AND conrelid = to_regclass(format('%I.oauth_tokens', s))
                        AND pg_get_constraintdef(oid) = 'UNIQUE (token_hash)')
           OR NOT EXISTS (SELECT 1 FROM pg_constraint WHERE contype = 'u'
                        AND conrelid = to_regclass(format('%I.oauth_authorization_codes', s))
                        AND pg_get_constraintdef(oid) = 'UNIQUE (code_hash)')
        THEN
            RAISE EXCEPTION 'schema % lacks an OAuth constraint', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
