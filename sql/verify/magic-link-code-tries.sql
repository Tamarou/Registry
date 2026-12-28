-- ABOUTME: Verify magic_link_tokens, in registry and every tenant schema that has it, has code_tries, required, with its default.
-- ABOUTME: Fails naming the schema that lacks it.

-- Verify registry:magic-link-code-tries on pg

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
        CONTINUE WHEN to_regclass(format('%I.magic_link_tokens', s)) IS NULL;
        IF NOT EXISTS (SELECT 1 FROM pg_attribute a
                        WHERE a.attrelid = to_regclass(format('%I.magic_link_tokens', s))
                          AND a.attname = 'code_tries' AND a.attnotnull AND a.atthasdef AND NOT a.attisdropped) THEN
            RAISE EXCEPTION 'magic_link_tokens in schema % lacks code_tries, required and with a default', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
