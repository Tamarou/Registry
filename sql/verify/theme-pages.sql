-- ABOUTME: Verify registry and every tenant schema that exists has theme_pages with its index and theme_settings, with a row in registry's.
-- ABOUTME: Fails naming the schema and what it lacks: a table, a column, the index or the row.

-- Verify registry:theme-pages on pg

BEGIN;

DO $$
DECLARE
    s       name;
    t       text;
    missing text;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regnamespace(format('%I', s)) IS NULL;

        FOREACH t IN ARRAY ARRAY['theme_pages', 'theme_settings'] LOOP
            IF to_regclass(format('%I.%I', s, t)) IS NULL THEN
                RAISE EXCEPTION 'schema % lacks the table %', s, t;
            END IF;

            SELECT string_agg(c, ', ') INTO missing
              FROM unnest(CASE t WHEN 'theme_pages' THEN ARRAY['id', 'page', 'source', 'base_version', 'saved_by', 'saved_at']
                                 ELSE ARRAY['only_row', 'version', 'is_own'] END) c
             WHERE NOT EXISTS (SELECT 1 FROM pg_attribute a
                                WHERE a.attrelid = to_regclass(format('%I.%I', s, t)) AND a.attname = c AND a.attnotnull AND NOT a.attisdropped);
            IF missing IS NOT NULL THEN
                RAISE EXCEPTION '% in schema % lacks the required column(s) %', t, s, missing;
            END IF;
        END LOOP;

        IF to_regclass(format('%I.theme_pages_page_saved_at_idx', s)) IS NULL THEN
            RAISE EXCEPTION 'theme_pages in schema % lacks its index on page and saved_at', s;
        END IF;
    END LOOP;

    -- A tenant may have no row, which means version 1: the release that still serves during the deploy makes such ones.
    IF NOT EXISTS (SELECT 1 FROM registry.theme_settings) THEN
        RAISE EXCEPTION 'theme_settings in schema registry has no row';
    END IF;
END $$;

ROLLBACK;
