-- ABOUTME: Verify offers, in registry and every tenant schema that has it, has removed_at, a time that may be empty and is unless it is set.
-- ABOUTME: Fails naming the schema that lacks it.

-- Verify registry:offers-removed-at on pg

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
        CONTINUE WHEN to_regclass(format('%I.offers', s)) IS NULL;
        IF NOT EXISTS (SELECT 1 FROM pg_attribute a
                        WHERE a.attrelid = to_regclass(format('%I.offers', s)) AND a.attname = 'removed_at'
                          AND a.atttypid = 'timestamptz'::regtype
                          AND NOT a.attnotnull AND NOT a.atthasdef AND NOT a.attisdropped) THEN
            RAISE EXCEPTION 'offers in schema % lacks removed_at, a timestamptz that may be empty and has no default', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
