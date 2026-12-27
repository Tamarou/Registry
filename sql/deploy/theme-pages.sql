-- ABOUTME: theme_pages holds a tenant's own version of a page, one row for each revision, in registry and every tenant schema.
-- ABOUTME: theme_settings says which version of the theme a tenant is on, and whether its theme is its own. Both can move with the tenant (ADR 009).

-- Deploy registry:theme-pages to pg
-- requires: copy-workflow-without-templates

BEGIN;

SET client_min_messages = 'warning';

-- The release still serving takes signups meanwhile. One that is still open has cloned a registry without these
-- tables, and the loop below would not see its tenant. This waits for it, and holds the next until these are there.
LOCK TABLE registry.tenants IN SHARE ROW EXCLUSIVE MODE;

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

        -- One row at most, because only_row can only be true. A tenant without one is on version 1.
        EXECUTE format($f$
            CREATE TABLE %I.theme_settings (
                only_row boolean PRIMARY KEY DEFAULT true CHECK (only_row),
                version  integer NOT NULL CHECK (version > 0),
                is_own   boolean NOT NULL DEFAULT false
            )
        $f$, s);
        EXECUTE format('INSERT INTO %I.theme_settings (version) VALUES (1)', s);
    END LOOP;
END $$;

COMMIT;
