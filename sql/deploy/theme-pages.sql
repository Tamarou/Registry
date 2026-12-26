-- ABOUTME: theme_pages holds a tenant's own version of a page, one row for each revision, in registry and every tenant schema.
-- ABOUTME: registry.tenants gets the version of the theme a tenant is on, and whether its theme is its own.

-- Deploy registry:theme-pages to pg
-- requires: copy-workflow-without-templates

BEGIN;

SET client_min_messages = 'warning';

-- Both have a default, so the release still serving goes on making tenants.
ALTER TABLE registry.tenants
    ADD COLUMN theme_version integer NOT NULL DEFAULT 1 CHECK (theme_version > 0),
    ADD COLUMN theme_is_own  boolean NOT NULL DEFAULT false;

COMMENT ON COLUMN registry.tenants.theme_version IS
    'The version of Registry''s theme that the tenant''s pages come from, or that its own theme was copied from.';
COMMENT ON COLUMN registry.tenants.theme_is_own IS
    'Whether the tenant''s own pages, in theme_pages of its schema, are shown in place of the shipped ones.';

DO $$
DECLARE
    s name;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regnamespace(format('%I', s)) IS NULL;

        -- saved_by has no foreign key: a tenant's admin need not be in registry.users.
        EXECUTE format($f$
            CREATE TABLE %I.theme_pages (
                id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
                page         text NOT NULL,
                source       text NOT NULL,
                base_version integer NOT NULL CHECK (base_version > 0),
                saved_by     uuid NOT NULL,
                saved_at     timestamp with time zone NOT NULL DEFAULT clock_timestamp()
            )
        $f$, s);
        -- With the default name, as clone_schema's LIKE ... INCLUDING ALL gives, so every schema names it alike.
        EXECUTE format('CREATE INDEX ON %I.theme_pages (page, saved_at DESC)', s);
    END LOOP;
END $$;

COMMIT;
