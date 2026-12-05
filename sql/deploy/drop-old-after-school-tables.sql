-- ABOUTME: Drops the old enrollment, session, waitlist, attendance, drop/transfer, payment-item and pricing-plan tables, with their triggers.
-- ABOUTME: Also drops the old waitlist position function and the pricing plan trigger functions, in registry and every tenant schema.

-- Deploy registry:drop-old-after-school-tables to pg
-- requires: retire-old-workflows

BEGIN;

SET client_min_messages = 'warning';

-- LOCKS: this runs in one transaction and holds about 100 locks per schema (ten tables
-- and their indexes). More than about 60 schemas at the default
-- max_locks_per_transaction (64) needs that setting raised before the deploy.
--
-- Bookings, sessions, waiting, attendance and prices live in entitlements,
-- resources, events, waitlist_entries and offers now; nothing reads these ten.
-- Nothing was sold through the old path, so no data is lost.
--
-- The revert has to put back each schema's own shape, and a tenant's shape is
-- whatever the changes since its clone did to it (index names, which function a
-- trigger calls), which a copy of registry's would not match. So before
-- anything goes, every statement that rebuilds a schema's ten tables, their
-- functions, indexes, keys, triggers and comments is written to
-- public.old_after_school_shapes, and the revert replays them. Only shapes are
-- kept, never rows. Names are schema-qualified because search_path is emptied
-- while they are written.
CREATE TABLE public.old_after_school_shapes (
    schema_name text    NOT NULL,
    seq         integer NOT NULL,
    statement   text    NOT NULL,
    PRIMARY KEY (schema_name, seq)
);
COMMENT ON TABLE public.old_after_school_shapes IS
    'The DDL that rebuilds the dropped old after-school tables, per schema; drop-old-after-school-tables'' revert replays it and drops this.';

DO $do$
DECLARE
    keep    text := current_setting('search_path');
    schemas name[];
    s       name;
    t       text;
    r       record;
    n       integer;
    ten     text[] := ARRAY['sessions', 'pricing_plans', 'enrollments', 'drop_requests', 'transfer_requests',
                            'waitlist', 'attendance_records', 'payment_items', 'session_events', 'session_teachers'];
    reg     regclass;
BEGIN
    SELECT array_agg(x) INTO schemas FROM (
        SELECT 'registry'::name AS x
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry') u;

    PERFORM set_config('search_path', 'pg_catalog', true);

    FOREACH s IN ARRAY schemas LOOP
        CONTINUE WHEN to_regnamespace(quote_ident(s)) IS NULL;
        n := 0;

        -- Functions, so the triggers can name them.
        FOR r IN SELECT pg_get_functiondef(p.oid) AS d FROM pg_proc p
                  WHERE p.pronamespace = to_regnamespace(quote_ident(s))
                    AND p.proname IN ('get_next_waitlist_position', 'pricing_plan_family_default',
                                      'pricing_plan_terms_immutable')
                  ORDER BY p.proname
        LOOP
            n := n + 1; INSERT INTO public.old_after_school_shapes VALUES (s, n, r.d);
        END LOOP;

        -- Tables, in the order their keys allow.
        FOR t IN SELECT x FROM unnest(ten) WITH ORDINALITY o(x, i) ORDER BY i LOOP
            reg := to_regclass(format('%I.%I', s, t));
            CONTINUE WHEN reg IS NULL;
            SELECT format('CREATE TABLE %I.%I (%s)', s, t, string_agg(
                       format('%I %s%s%s', a.attname, format_type(a.atttypid, a.atttypmod),
                              CASE WHEN a.atthasdef THEN ' DEFAULT ' || pg_get_expr(d.adbin, d.adrelid) ELSE '' END,
                              CASE WHEN a.attnotnull THEN ' NOT NULL' ELSE '' END), ', ' ORDER BY a.attnum))
              INTO r.d
              FROM pg_attribute a LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
             WHERE a.attrelid = reg AND a.attnum > 0 AND NOT a.attisdropped;
            n := n + 1; INSERT INTO public.old_after_school_shapes VALUES (s, n, r.d);
        END LOOP;

        -- Primary keys, unique and check constraints, then indexes that back none.
        FOR t IN SELECT x FROM unnest(ten) WITH ORDINALITY o(x, i) ORDER BY i LOOP
            reg := to_regclass(format('%I.%I', s, t));
            CONTINUE WHEN reg IS NULL;
            -- pricing_plans' three checks on varchar columns are saved as they were written:
            -- the text pg_get_constraintdef prints re-parses to a different tree, which
            -- dumps differently, so a replay would not restore them exactly.
            FOR r IN SELECT format('ALTER TABLE %I.%I ADD CONSTRAINT %I %s', s, t, c.conname, CASE c.conname
                           WHEN 'pricing_plans_plan_scope_check' THEN
                               'CHECK (plan_scope IN (''customer'', ''tenant'', ''platform''))'
                           WHEN 'pricing_plans_pricing_model_type_check' THEN
                               'CHECK (pricing_model_type IN (''fixed'', ''percentage'', ''tiered'', ''hybrid'', ''transaction_fee''))'
                           WHEN 'pricing_plans_percentage_rate_check' THEN
                               'CHECK (( pricing_configuration->>''percentage'' IS NULL AND
                      pricing_model_type NOT IN (''percentage'', ''hybrid'', ''revenue_share'') ) OR
                    CASE WHEN pricing_configuration->>''percentage''
                              ~ ''^[+-]?([0-9]+\.?[0-9]*|\.[0-9]+)([eE][+-]?[0-9]+)?$''
                         THEN (pricing_configuration->>''percentage'')::numeric BETWEEN 0 AND 1
                          AND (pricing_configuration->>''percentage'')::numeric
                              = round( (pricing_configuration->>''percentage'')::numeric, 4 )
                         ELSE false
                    END )'
                           ELSE pg_get_constraintdef(c.oid) END) AS d
                       FROM pg_constraint c WHERE c.conrelid = reg AND c.contype IN ('p', 'u', 'c')
                      ORDER BY c.contype, c.conname
            LOOP
                n := n + 1; INSERT INTO public.old_after_school_shapes VALUES (s, n, r.d);
            END LOOP;
            FOR r IN SELECT pg_get_indexdef(i.indexrelid) AS d FROM pg_index i
                      WHERE i.indrelid = reg
                        AND NOT EXISTS (SELECT 1 FROM pg_constraint k WHERE k.conindid = i.indexrelid AND k.contype IN ('p', 'u'))
                      ORDER BY i.indexrelid
            LOOP
                n := n + 1; INSERT INTO public.old_after_school_shapes VALUES (s, n, r.d);
            END LOOP;
        END LOOP;

        -- Foreign keys out of the ten, then the ones into them from tables that stay.
        FOR t IN SELECT x FROM unnest(ten) WITH ORDINALITY o(x, i) ORDER BY i LOOP
            reg := to_regclass(format('%I.%I', s, t));
            CONTINUE WHEN reg IS NULL;
            FOR r IN SELECT format('ALTER TABLE %s ADD CONSTRAINT %I %s', c.conrelid::regclass, c.conname, pg_get_constraintdef(c.oid)) AS d
                       FROM pg_constraint c WHERE c.conrelid = reg AND c.contype = 'f'
                      ORDER BY c.conname
            LOOP
                n := n + 1; INSERT INTO public.old_after_school_shapes VALUES (s, n, r.d);
            END LOOP;
        END LOOP;
        -- Keys into the ten from tables that stay. One is known: a tenant cloned before
        -- platform-entitlement-replaces-plan-link still holds its copy of registry.tenants,
        -- whose dead platform_pricing_plan_id column keys into the tenant's own pricing_plans
        -- (the column stays; the key goes). A tenant's tenant_pricing_relationships may hold
        -- another. Any such key is saved here, named, and dropped; one from a table that is
        -- itself one of the ten, in any schema, is not: it is saved under its own table's
        -- schema above and goes with that table.
        FOR r IN SELECT format('ALTER TABLE %s ADD CONSTRAINT %I %s', c.conrelid::regclass, c.conname, pg_get_constraintdef(c.oid)) AS d,
                        c.conrelid::regclass AS tbl, c.conname
                   FROM pg_constraint c
                  WHERE c.contype = 'f'
                    AND c.confrelid IN (SELECT to_regclass(format('%I.%I', s, x)) FROM unnest(ten) x)
                    AND c.conrelid NOT IN (SELECT oid FROM pg_class WHERE relname = ANY (ten) AND relkind = 'r')
                  ORDER BY c.conname
        LOOP
            n := n + 1; INSERT INTO public.old_after_school_shapes VALUES (s, n, r.d);
            EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', r.tbl, r.conname);
        END LOOP;

        -- Triggers, then comments.
        FOR t IN SELECT x FROM unnest(ten) WITH ORDINALITY o(x, i) ORDER BY i LOOP
            reg := to_regclass(format('%I.%I', s, t));
            CONTINUE WHEN reg IS NULL;
            FOR r IN SELECT pg_get_triggerdef(g.oid) AS d FROM pg_trigger g
                      WHERE g.tgrelid = reg AND NOT g.tgisinternal ORDER BY g.tgname
            LOOP
                n := n + 1; INSERT INTO public.old_after_school_shapes VALUES (s, n, r.d);
            END LOOP;
            IF obj_description(reg, 'pg_class') IS NOT NULL THEN
                n := n + 1;
                INSERT INTO public.old_after_school_shapes
                VALUES (s, n, format('COMMENT ON TABLE %I.%I IS %L', s, t, obj_description(reg, 'pg_class')));
            END IF;
            FOR r IN SELECT a.attname, col_description(reg, a.attnum) AS c FROM pg_attribute a
                      WHERE a.attrelid = reg AND a.attnum > 0 AND NOT a.attisdropped
                        AND col_description(reg, a.attnum) IS NOT NULL ORDER BY a.attnum
            LOOP
                n := n + 1;
                INSERT INTO public.old_after_school_shapes
                VALUES (s, n, format('COMMENT ON COLUMN %I.%I.%I IS %L', s, t, r.attname, r.c));
            END LOOP;
        END LOOP;
    END LOOP;

    PERFORM set_config('search_path', keep, true);

    -- Every schema's tables in one statement, so a key from one schema's old table
    -- into another's is no obstacle, and before any function: a tenant's copied
    -- trigger can name registry's function. No CASCADE: a key from a surviving
    -- table that was not dropped above must fail the drop, not vanish.
    SELECT string_agg(format('%I.%I', n.nspname, c.relname), ', ') INTO t
      FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE c.relkind = 'r' AND c.relname = ANY (ten) AND n.nspname = ANY (schemas::text[]);
    IF t IS NOT NULL THEN
        EXECUTE 'DROP TABLE ' || t;
    END IF;

    FOREACH s IN ARRAY schemas LOOP
        CONTINUE WHEN to_regnamespace(quote_ident(s)) IS NULL;
        EXECUTE format('DROP FUNCTION IF EXISTS %I.get_next_waitlist_position(uuid)', s);
        EXECUTE format('DROP FUNCTION IF EXISTS %I.pricing_plan_family_default()', s);
        EXECUTE format('DROP FUNCTION IF EXISTS %I.pricing_plan_terms_immutable()', s);
    END LOOP;
END $do$;

COMMIT;
