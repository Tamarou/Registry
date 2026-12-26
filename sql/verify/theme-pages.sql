-- ABOUTME: Verify registry and every tenant schema that exists has theme_pages, with each column and its index.
-- ABOUTME: Fails naming the schema and what it lacks, or the column that registry.tenants lacks.

-- Verify registry:theme-pages on pg

BEGIN;

DO $$
DECLARE
    s       name;
    missing text;
BEGIN
    SELECT string_agg(c, ', ') INTO missing FROM unnest(ARRAY['theme_version', 'theme_is_own']) c
     WHERE NOT EXISTS (SELECT 1 FROM pg_attribute a
                        WHERE a.attrelid = 'registry.tenants'::regclass AND a.attname = c AND a.attnotnull AND NOT a.attisdropped);
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'registry.tenants lacks the required column(s) %', missing;
    END IF;

    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regnamespace(format('%I', s)) IS NULL;
        IF to_regclass(format('%I.theme_pages', s)) IS NULL THEN
            RAISE EXCEPTION 'schema % lacks the table theme_pages', s;
        END IF;

        SELECT string_agg(c, ', ') INTO missing FROM unnest(ARRAY['id', 'page', 'source', 'base_version', 'saved_by', 'saved_at']) c
         WHERE NOT EXISTS (SELECT 1 FROM pg_attribute a
                            WHERE a.attrelid = to_regclass(format('%I.theme_pages', s)) AND a.attname = c AND a.attnotnull AND NOT a.attisdropped);
        IF missing IS NOT NULL THEN
            RAISE EXCEPTION 'theme_pages in schema % lacks the required column(s) %', s, missing;
        END IF;

        IF to_regclass(format('%I.theme_pages_page_saved_at_idx', s)) IS NULL THEN
            RAISE EXCEPTION 'theme_pages in schema % lacks its index on page and saved_at', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
