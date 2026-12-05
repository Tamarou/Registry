-- ABOUTME: Recreates the ten old tables, their indexes, keys, triggers and functions, empty, in registry and every tenant schema.
-- ABOUTME: LOSSY: shapes only, replayed from public.old_after_school_shapes; the rows the deploy dropped cannot be recovered.

-- Revert registry:drop-old-after-school-tables from pg

-- LOSSY REVERT.  The deploy drops the tables, so their rows are gone; nothing
-- was sold through the old path, so none that mattered.  Each schema gets back
-- the exact DDL the deploy saved for it, so a tenant cloned long ago comes back
-- with the names and function references its own history gave it.  A schema
-- with nothing saved (a tenant made after the deploy, cloned from a registry
-- without the tables) gets registry's, aimed at itself.

BEGIN;

SET client_min_messages = 'warning';

DO $do$
DECLARE
    schemas name[];
    s       name;
    src     name;
    r       record;
BEGIN
    SELECT array_agg(x) INTO schemas FROM (
        SELECT 'registry'::name AS x
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry') u;

    FOREACH s IN ARRAY schemas LOOP
        CONTINUE WHEN to_regnamespace(quote_ident(s)) IS NULL;
        CONTINUE WHEN to_regclass(format('%I.sessions', s)) IS NOT NULL;

        src := CASE WHEN EXISTS (SELECT 1 FROM public.old_after_school_shapes WHERE schema_name = s)
                    THEN s ELSE 'registry' END;
        FOR r IN SELECT statement FROM public.old_after_school_shapes WHERE schema_name = src ORDER BY seq LOOP
            EXECUTE CASE WHEN src = s THEN r.statement
                         ELSE replace(r.statement, 'registry.', quote_ident(s) || '.') END;
        END LOOP;
    END LOOP;
END $do$;

DROP TABLE public.old_after_school_shapes;

COMMIT;
