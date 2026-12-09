-- ABOUTME: clone_schema copies triggers with pg_get_triggerdef, keeping DEFERRABLE, WHEN and UPDATE OF.
-- ABOUTME: registry.sync_tenant_code re-copies functions and triggers into every tenant, and runs once now.

-- Deploy registry:clone-schema-keeps-triggers to pg
-- requires: connector-tool-calls-meter

BEGIN;

SET client_min_messages = 'warning';

-- Triggers were rebuilt from timing, event and level alone, so a tenant cloned after
-- deploy lost CONSTRAINT / DEFERRABLE INITIALLY DEFERRED, UPDATE OF column lists and WHEN
-- clauses (offer_versions_require_payment_plan, locations_time_zone_known,
-- payments_offer_version_stamp, resources_keep_platform_offer_name, ...).
CREATE OR REPLACE FUNCTION registry.clone_schema(
    dest_schema text,
    source_schema text DEFAULT 'registry',
    show_details boolean DEFAULT false,
    include_recs boolean DEFAULT false
) RETURNS void AS
$BODY$

--  This function will clone all sequences, tables, data, views & functions from any existing schema to a new one
-- SAMPLE CALL:
-- SELECT clone_schema('public', 'new_schema');
-- SELECT clone_schema('public', 'new_schema', TRUE);
-- SELECT clone_schema('public', 'new_schema', TRUE, TRUE);

DECLARE
  src_oid          oid;
  tbl_oid          oid;
  func_oid         oid;
  object           text;
  buffer           text;
  srctbl           text;
  default_         text;
  column_          text;
  qry              text;
  xrec             record;
  dest_qry         text;
  v_def            text;
  seqval           bigint;
  sq_last_value    bigint;
  sq_max_value     bigint;
  sq_start_value   bigint;
  sq_increment_by  bigint;
  sq_min_value     bigint;
  sq_cache_value   bigint;
  sq_log_cnt       bigint;
  sq_is_called     boolean;
  sq_is_cycled     boolean;
  sq_cycled        char(10);
  rec              record;
  source_schema_dot text = source_schema || '.';
  dest_schema_dot text = dest_schema || '.';

BEGIN

  -- Check that source_schema exists
  SELECT oid INTO src_oid
  FROM pg_namespace
  WHERE nspname = quote_ident(source_schema);
  IF NOT FOUND
  THEN
    RAISE NOTICE 'source schema % does not exist!', source_schema;
    RETURN ;
  END IF;

  -- Check that dest_schema does not yet exist
  PERFORM nspname
  FROM pg_namespace
  WHERE nspname = quote_ident(dest_schema);
  IF FOUND
  THEN
    RAISE NOTICE 'dest schema % already exists!', dest_schema;
    RETURN ;
  END IF;

  EXECUTE 'CREATE SCHEMA ' || quote_ident(dest_schema) ;

  -- Defaults search_path to destination schema
  PERFORM set_config('search_path', dest_schema, true);

  -- Create sequences
  -- TODO: Find a way to make this sequence's owner is the correct table.
  FOR object IN
  SELECT sequence_name::text
  FROM information_schema.sequences
  WHERE sequence_schema = quote_ident(source_schema)
  LOOP
    EXECUTE 'CREATE SEQUENCE ' || quote_ident(dest_schema) || '.' || quote_ident(object);
    srctbl := quote_ident(source_schema) || '.' || quote_ident(object);

    -- Get sequence parameters for PostgreSQL 17 compatibility
    EXECUTE 'SELECT s.seqstart, s.seqmax, s.seqstart, s.seqincrement, s.seqmin, s.seqcache, 0 as log_cnt, s.seqcycle, false as is_called
              FROM pg_sequence s
              JOIN pg_class c ON s.seqrelid = c.oid
              WHERE c.relname = ' || quote_literal(object) || ' AND c.relnamespace = (SELECT oid FROM pg_namespace WHERE nspname = ' || quote_literal(source_schema) || ');'
    INTO sq_last_value, sq_max_value, sq_start_value, sq_increment_by, sq_min_value, sq_cache_value, sq_log_cnt, sq_is_cycled, sq_is_called ;

    IF sq_is_cycled
    THEN
      sq_cycled := 'CYCLE';
    ELSE
      sq_cycled := 'NO CYCLE';
    END IF;

    EXECUTE 'ALTER SEQUENCE '   || quote_ident(dest_schema) || '.' || quote_ident(object)
            || ' INCREMENT BY ' || sq_increment_by
            || ' MINVALUE '     || sq_min_value
            || ' MAXVALUE '     || sq_max_value
            || ' START WITH '   || sq_start_value
            || ' RESTART '      || sq_min_value
            || ' CACHE '        || sq_cache_value
            || ' ' || sq_cycled || ' ;' ;

    buffer := quote_ident(dest_schema) || '.' || quote_ident(object);
    IF include_recs
    THEN
      EXECUTE 'SELECT setval( ''' || buffer || ''', ' || sq_last_value || ', ' || sq_is_called || ');' ;
    ELSE
      EXECUTE 'SELECT setval( ''' || buffer || ''', ' || sq_start_value || ', ' || sq_is_called || ');' ;
    END IF;
  END LOOP;

  -- Create tables
  FOR object IN
  SELECT TABLE_NAME::text
  FROM information_schema.tables
  WHERE table_schema = quote_ident(source_schema)
        AND table_type = 'BASE TABLE'

  LOOP
    buffer := quote_ident(dest_schema) || '.' || quote_ident(object);
    EXECUTE 'CREATE TABLE ' || buffer || ' (LIKE ' || quote_ident(source_schema) || '.' || quote_ident(object) || ' INCLUDING ALL)';

    FOR column_, default_ IN
    SELECT column_name::text,
      REPLACE(column_default::text, source_schema, dest_schema)
    FROM information_schema.COLUMNS
    WHERE table_schema = dest_schema
          AND TABLE_NAME = object
          AND column_default LIKE 'nextval(%' || quote_ident(source_schema) || '%::regclass)'
    LOOP
      EXECUTE 'ALTER TABLE ' || buffer || ' ALTER COLUMN ' || column_ || ' SET DEFAULT ' || default_;
    END LOOP;


  END LOOP;

  --  add FK constraint
  FOR xrec IN
  SELECT ct.conname as fk_name, rn.relname as tb_name,  'ALTER TABLE ' || quote_ident(dest_schema) || '.' || quote_ident(rn.relname)
         || ' ADD CONSTRAINT ' || quote_ident(ct.conname) || ' ' || replace(pg_get_constraintdef(ct.oid), source_schema_dot, '') || ';' as qry
  FROM pg_constraint ct
    JOIN pg_class rn ON rn.oid = ct.conrelid
  WHERE connamespace = src_oid
        AND rn.relkind = 'r'
        AND ct.contype = 'f'

  LOOP
    --RAISE NOTICE 'DEF: %', xrec.qry;
    EXECUTE xrec.qry;
  END LOOP;

  -- Create functions
  FOR xrec IN
  SELECT proname as func_name, oid as func_oid
  FROM pg_proc
  WHERE pronamespace = src_oid

  LOOP
    SELECT pg_get_functiondef(xrec.func_oid) INTO qry;
    SELECT replace(qry, source_schema_dot, '') INTO dest_qry;
    EXECUTE dest_qry;
  END LOOP;

  -- add Table Triggers, from pg_get_triggerdef so DEFERRABLE, WHEN and UPDATE OF survive.
  -- The search_path is dest_schema, so the definition qualifies the source table and
  -- function with source_schema; stripping that leaves them to resolve in dest_schema.
  FOR rec IN
  SELECT pg_get_triggerdef(trg.oid) AS def
  FROM pg_trigger trg
    JOIN pg_class tbl ON trg.tgrelid = tbl.oid
  WHERE NOT trg.tgisinternal
        AND trg.tgname NOT LIKE 'pg_sync_pg%'
        AND tbl.relnamespace = src_oid

  LOOP
    EXECUTE replace(rec.def, source_schema_dot, '');
  END LOOP;

  -- Create views
  FOR object IN
  SELECT table_name::text,
    view_definition
  FROM information_schema.views
  WHERE table_schema = quote_ident(source_schema)

  LOOP
    buffer := quote_ident(dest_schema) || '.' || quote_ident(object);
    SELECT replace(view_definition, source_schema_dot, '') INTO v_def
    FROM information_schema.views
    WHERE table_schema = quote_ident(source_schema)
          AND table_name = quote_ident(object);
    EXECUTE 'CREATE OR REPLACE VIEW ' || buffer || ' AS ' || v_def || ';' ;

  END LOOP;

  RETURN;

END;

$BODY$
LANGUAGE plpgsql VOLATILE
COST 100;

-- Tenants hold their own copies of registry's functions and triggers, so changing a
-- registry trigger function never reached a tenant cloned earlier. A migration that
-- changes one (or a trigger) ends with SELECT registry.sync_tenant_code(); it
-- re-copies every function and trigger into every tenant exactly as clone_schema does.
--
-- Every 'registry.' is stripped from the copies, so a trigger function that reads
-- registry tables must return early on TG_TABLE_SCHEMA <> 'registry'.
--
-- A tenant that cannot be synced (a same-named function of another return type, say) is
-- warned about and skipped, so one odd tenant never blocks the rest or the deploy; the
-- slugs of those tenants are returned, and verify fails while any remain. A tenant
-- lacking a table has no trigger for it, and that is not a failure.
CREATE FUNCTION registry.sync_tenant_code() RETURNS text[] AS
$BODY$
DECLARE
  s      text;
  r      record;
  saved  text := current_setting('search_path');
  failed text[] := '{}';
BEGIN
  FOR s IN SELECT slug FROM registry.tenants WHERE slug <> 'registry' AND to_regnamespace(quote_ident(slug)) IS NOT NULL LOOP
    BEGIN
      PERFORM set_config('search_path', quote_ident(s), true);
      FOR r IN SELECT oid FROM pg_proc WHERE pronamespace = 'registry'::regnamespace LOOP
        EXECUTE replace(pg_get_functiondef(r.oid), 'registry.', '');
      END LOOP;
      FOR r IN
        SELECT c.relname, g.tgname, pg_get_triggerdef(g.oid) AS def
          FROM pg_trigger g JOIN pg_class c ON c.oid = g.tgrelid
         WHERE NOT g.tgisinternal AND c.relnamespace = 'registry'::regnamespace
      LOOP
        CONTINUE WHEN to_regclass(format('%I.%I', s, r.relname)) IS NULL;
        EXECUTE format('DROP TRIGGER IF EXISTS %I ON %I.%I', r.tgname, s, r.relname);
        EXECUTE replace(r.def, 'registry.', '');
      END LOOP;
    EXCEPTION WHEN others THEN
      RAISE WARNING 'sync_tenant_code: tenant % not synced: %', s, SQLERRM;
      failed := failed || s;
    END;
  END LOOP;
  PERFORM set_config('search_path', saved, true);
  RETURN failed;
END;
$BODY$
LANGUAGE plpgsql VOLATILE;

-- Bring tenants cloned before this change in line.
DO $$ BEGIN PERFORM registry.sync_tenant_code(); END $$;

COMMIT;
