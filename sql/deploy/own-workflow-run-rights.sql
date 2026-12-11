-- ABOUTME: A tenant's entitlements name their holder in registry.tenants, and each tenant-authored workflow gets its own $0 run right.
-- ABOUTME: Backfills the offer, version, meter and entitlement the authoring step now writes; revert deletes those by their derived ids.

-- Deploy registry:own-workflow-run-rights to pg
-- requires: workflow-provenance

BEGIN;

SET client_min_messages = 'warning';

-- The holder of a tenant-schema entitlement is a tenant, and registry.tenants is the one list of
-- them: each schema's own copy of the table is empty and is never read.
DO $$
DECLARE
    s name;
BEGIN
    FOR s IN SELECT slug::name FROM registry.tenants WHERE slug != 'registry' LOOP
        CONTINUE WHEN to_regclass(format('%I.entitlements', s)) IS NULL;
        -- Already pointed at registry (a schema cloned after clone_schema changed, or this run twice).
        CONTINUE WHEN EXISTS (SELECT 1 FROM pg_constraint
                               WHERE conrelid = format('%I.entitlements', s)::regclass
                                 AND conname = 'entitlements_holder_tenant_id_fkey'
                                 AND confrelid = 'registry.tenants'::regclass);
        EXECUTE format('ALTER TABLE %I.entitlements DROP CONSTRAINT entitlements_holder_tenant_id_fkey', s);
        EXECUTE format('ALTER TABLE %I.entitlements ADD CONSTRAINT entitlements_holder_tenant_id_fkey
                        FOREIGN KEY (holder_tenant_id) REFERENCES registry.tenants (id)', s);
    END LOOP;
END $$;

-- clone_schema, as clone-schema-keeps-triggers left it, with the same FK for a new tenant.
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

  -- A tenant holds rights in its own schema, and the holder is a real tenant: the
  -- one list is registry.tenants, not this schema's empty copy of it.
  IF to_regclass(quote_ident(dest_schema) || '.entitlements') IS NOT NULL THEN
    EXECUTE 'ALTER TABLE ' || quote_ident(dest_schema) || '.entitlements DROP CONSTRAINT entitlements_holder_tenant_id_fkey';
    EXECUTE 'ALTER TABLE ' || quote_ident(dest_schema) || '.entitlements ADD CONSTRAINT entitlements_holder_tenant_id_fkey FOREIGN KEY (holder_tenant_id) REFERENCES registry.tenants (id)';
  END IF;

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

-- Each workflow a tenant authored (authored_by is its own schema) and has no run:<slug> resource for
-- gets what Registry::DAO::Workflow->grant_own_run_right writes: the resource, an offer
-- "<name>, internal use", one published $0 version with a workflow_runs meter, and the tenant's
-- open-ended entitlement. Ids derive from the schema and slug, so the revert finds exactly these.
DO $$
DECLARE
    s name;
    tenant uuid;
    w record;
    k text;
    res uuid; off uuid; ver uuid;
BEGIN
    FOR s IN SELECT slug::name FROM registry.tenants WHERE slug != 'registry' LOOP
        CONTINUE WHEN to_regclass(format('%I.workflows', s)) IS NULL
                   OR to_regclass(format('%I.entitlements', s)) IS NULL;
        SELECT id INTO tenant FROM registry.tenants WHERE slug = s;
        FOR w IN EXECUTE format($q$
            SELECT slug, name FROM %1$I.workflows x
             WHERE authored_by = %1$L
               AND NOT EXISTS (SELECT 1 FROM %1$I.resources r WHERE r.name = 'run:' || x.slug)$q$, s)
        LOOP
            k   := s || '/' || w.slug;
            res := md5('own-workflow-run-rights/resource/' || k)::uuid;
            off := md5('own-workflow-run-rights/offer/' || k)::uuid;
            ver := md5('own-workflow-run-rights/version/' || k)::uuid;
            EXECUTE format('INSERT INTO %I.resources (id, name, kind) VALUES ($1, $2, ''unbounded'')', s)
                USING res, 'run:' || w.slug;
            EXECUTE format('INSERT INTO %I.offers (id, name) VALUES ($1, $2)', s)
                USING off, w.name || ', internal use';
            EXECUTE format($q$INSERT INTO %I.offer_versions
                (id, offer_id, version, resource_id, price_cents, units_per_acceptance, per_booking_cap, policies, conditions)
                VALUES ($1, $2, 1, $3, 0, 1, 1, '{"refund": {"kind": "none"}}', '[{"kind": "holder_is_offerer"}]')$q$, s)
                USING ver, off, res;
            EXECUTE format('INSERT INTO %I.offer_version_payment_plans (offer_version_id, id, kind) VALUES ($1, ''one_time'', ''one_time'')', s)
                USING ver;
            EXECUTE format('INSERT INTO %I.offer_version_meters (offer_version_id, meter_key, unit_price_cents, currency) VALUES ($1, ''workflow_runs'', 0, ''usd'')', s)
                USING ver;
            EXECUTE format('UPDATE %I.offer_versions SET published_at = now() WHERE id = $1', s) USING ver;
            EXECUTE format($q$INSERT INTO %I.entitlements (id, holder_tenant_id, offer_version_id, payment_plan_id, in_effect)
                VALUES ($1, $2, $3, 'one_time', tstzrange(now(), NULL, '[)'))$q$, s)
                USING md5('own-workflow-run-rights/entitlement/' || k)::uuid, tenant, ver;
        END LOOP;
    END LOOP;
END $$;

-- Tenants hold copies of registry's functions: re-copy the ones this change replaced.
DO $$ BEGIN PERFORM registry.sync_tenant_code(); END $$;

COMMIT;
