-- ABOUTME: Registered OAuth clients, authorization codes and tokens for the Claude connector, in registry and every tenant schema.
-- ABOUTME: Codes and tokens store only a hash; a refresh-only column on an access token is refused by a CHECK.

-- Deploy registry:oauth-connector to pg
-- requires: metering-subscription-replaceable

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
        CONTINUE WHEN to_regclass(format('%I.users', s)) IS NULL;
        EXECUTE format($f$
            CREATE TABLE %1$I.oauth_clients (
                id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
                client_name text NOT NULL CHECK (length(client_name) BETWEEN 1 AND 200),
                redirect_uris text[] NOT NULL CHECK (cardinality(redirect_uris) BETWEEN 1 AND 10),
                -- shortcut: a total bound (2000 a URI), not per element; the DAO checks each one
                CHECK (char_length(array_to_string(redirect_uris, ' ')) <= 2000 * cardinality(redirect_uris) + cardinality(redirect_uris) - 1),
                created_at timestamptz NOT NULL DEFAULT now()
            )
        $f$, s);
        EXECUTE format($f$
            CREATE TABLE %1$I.oauth_authorization_codes (
                id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
                code_hash text NOT NULL UNIQUE,
                client_id uuid NOT NULL REFERENCES %1$I.oauth_clients ON DELETE CASCADE,
                user_id uuid NOT NULL REFERENCES %1$I.users ON DELETE CASCADE,
                tenant_id uuid NOT NULL,
                redirect_uri text NOT NULL,
                code_challenge text NOT NULL,
                scopes text[] NOT NULL,
                resource text NOT NULL,
                expires_at timestamptz NOT NULL,
                consumed_at timestamptz,
                created_at timestamptz NOT NULL DEFAULT now()
            )
        $f$, s);
        EXECUTE format($f$
            CREATE TABLE %1$I.oauth_tokens (
                id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
                token_hash text NOT NULL UNIQUE,
                kind text NOT NULL CHECK (kind IN ('access', 'refresh')),
                grant_id uuid NOT NULL,
                client_id uuid NOT NULL REFERENCES %1$I.oauth_clients ON DELETE CASCADE,
                user_id uuid NOT NULL REFERENCES %1$I.users ON DELETE CASCADE,
                tenant_id uuid NOT NULL,
                scopes text[] NOT NULL,
                resource text NOT NULL,
                expires_at timestamptz NOT NULL,
                rotated_at timestamptz,
                revoked_at timestamptz,
                last_used_at timestamptz,
                created_at timestamptz NOT NULL DEFAULT now(),
                CHECK (rotated_at IS NULL OR kind = 'refresh')
            )
        $f$, s);
        EXECUTE format('CREATE INDEX oauth_tokens_grant_id_idx ON %I.oauth_tokens (grant_id)', s);
        EXECUTE format('CREATE INDEX oauth_tokens_user_id_idx ON %I.oauth_tokens (user_id)', s);
    END LOOP;
END $$;

COMMIT;
