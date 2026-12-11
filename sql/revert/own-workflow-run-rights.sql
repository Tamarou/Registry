-- ABOUTME: Removes the run rights own-workflow-run-rights backfilled, and returns tenant entitlements' holder FK to each schema's own tenants copy.
-- ABOUTME: Any other tenant-held entitlement could exist only through this change, so it goes too; clone_schema returns to clone-schema-keeps-triggers'.

-- Revert registry:own-workflow-run-rights from pg

BEGIN;

SET client_min_messages = 'warning';

DO $$
DECLARE
    s name;
BEGIN
    -- An array, not a cursor over registry.tenants: dropping a FK that references it needs no open scan of it.
    FOREACH s IN ARRAY coalesce((SELECT array_agg(slug::name) FROM registry.tenants WHERE slug != 'registry'), '{}') LOOP
        CONTINUE WHEN to_regclass(format('%I.entitlements', s)) IS NULL;
        -- The old FK allowed no tenant holder in a tenant schema, so none can stay.
        EXECUTE format('DELETE FROM %I.entitlements WHERE holder_tenant_id IS NOT NULL', s);
        -- The backfilled rows, by the ids it derived; their children go with the version.
        -- A published version, its plans and its meters are append-only: off for these deletes only.
        EXECUTE format('ALTER TABLE %I.offer_versions DISABLE TRIGGER offer_versions_immutable', s);
        EXECUTE format('ALTER TABLE %I.offer_version_payment_plans DISABLE TRIGGER offer_version_payment_plans_immutable', s);
        EXECUTE format('ALTER TABLE %I.offer_version_meters DISABLE TRIGGER offer_version_meters_guard', s);
        EXECUTE format($q$DELETE FROM %1$I.offer_versions WHERE id IN
            (SELECT md5('own-workflow-run-rights/version/' || %2$L || '/' || slug)::uuid FROM %1$I.workflows)$q$, s, s);
        EXECUTE format('ALTER TABLE %I.offer_versions ENABLE TRIGGER offer_versions_immutable', s);
        EXECUTE format('ALTER TABLE %I.offer_version_payment_plans ENABLE TRIGGER offer_version_payment_plans_immutable', s);
        EXECUTE format('ALTER TABLE %I.offer_version_meters ENABLE TRIGGER offer_version_meters_guard', s);
        EXECUTE format($q$DELETE FROM %1$I.offers o WHERE o.id IN
            (SELECT md5('own-workflow-run-rights/offer/' || %2$L || '/' || slug)::uuid FROM %1$I.workflows)$q$, s, s);
        EXECUTE format($q$DELETE FROM %1$I.resources r WHERE r.id IN
            (SELECT md5('own-workflow-run-rights/resource/' || %2$L || '/' || slug)::uuid FROM %1$I.workflows)$q$, s, s);
        EXECUTE format('ALTER TABLE %I.entitlements DROP CONSTRAINT entitlements_holder_tenant_id_fkey', s);
        EXECUTE format('ALTER TABLE %1$I.entitlements ADD CONSTRAINT entitlements_holder_tenant_id_fkey
                        FOREIGN KEY (holder_tenant_id) REFERENCES %1$I.tenants (id)', s);
    END LOOP;
END $$;

-- clone_schema as clone-schema-keeps-triggers left it.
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

-- Tenants hold copies of registry's functions: re-copy the ones this change replaced.
DO $$ BEGIN PERFORM registry.sync_tenant_code(); END $$;

COMMIT;
