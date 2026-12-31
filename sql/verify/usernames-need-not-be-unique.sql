-- ABOUTME: Verify that neither registry nor any tenant schema lets a username belong to one account only.
-- ABOUTME: Fails naming the schema and the index.

-- Verify registry:usernames-need-not-be-unique on pg

BEGIN;

DO $$
DECLARE
    s name;
    i name;
BEGIN
    -- The index, which a UNIQUE constraint has too.
    SELECT t.slug, x.indexrelid::regclass::text INTO s, i
      FROM (SELECT 'registry' AS slug UNION SELECT slug FROM registry.tenants) t
      JOIN pg_index x ON x.indrelid = to_regclass(format('%I.users', t.slug)) AND x.indisunique AND x.indnkeyatts = 1
      JOIN pg_attribute a ON a.attrelid = x.indrelid AND a.attname = 'username' AND a.attnum = x.indkey[0]
     LIMIT 1;
    IF FOUND THEN
        RAISE EXCEPTION 'users in schema % still needs each username to be unique: %', s, i;
    END IF;
END $$;

ROLLBACK;
