--
-- PostgreSQL database dump
--


-- Dumped from database version 16.16 (Ubuntu 16.16-0ubuntu0.24.04.1)
-- Dumped by pg_dump version 16.16 (Ubuntu 16.16-0ubuntu0.24.04.1)

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: registry; Type: SCHEMA; Schema: -; Owner: postgres
--

CREATE SCHEMA registry;


ALTER SCHEMA registry OWNER TO postgres;

--
-- Name: sqitch; Type: SCHEMA; Schema: -; Owner: postgres
--

CREATE SCHEMA sqitch;


ALTER SCHEMA sqitch OWNER TO postgres;

--
-- Name: SCHEMA sqitch; Type: COMMENT; Schema: -; Owner: postgres
--

COMMENT ON SCHEMA sqitch IS 'Sqitch database deployment metadata v1.1.';


--
-- Name: btree_gist; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS btree_gist WITH SCHEMA public;


--
-- Name: EXTENSION btree_gist; Type: COMMENT; Schema: -; Owner: 
--

COMMENT ON EXTENSION btree_gist IS 'support for indexing common datatypes in GiST';


--
-- Name: notification_channel; Type: TYPE; Schema: registry; Owner: postgres
--

CREATE TYPE registry.notification_channel AS ENUM (
    'email',
    'in_app',
    'sms'
);


ALTER TYPE registry.notification_channel OWNER TO postgres;

--
-- Name: notification_type; Type: TYPE; Schema: registry; Owner: postgres
--

CREATE TYPE registry.notification_type AS ENUM (
    'attendance_missing',
    'attendance_reminder',
    'general',
    'magic_link_login',
    'magic_link_invite',
    'email_verification',
    'passkey_registered',
    'passkey_removed',
    'message_announcement',
    'message_update',
    'message_emergency',
    'enrollment_confirmation',
    'waitlist_joined',
    'domain_verified',
    'domain_verification_failed',
    'waitlist_offer',
    'waitlist_expiration',
    'waitlist_offered',
    'waitlist_lapsed',
    'signup_waitlist_joined',
    'signup_place_offered',
    'signup_place_lapsed'
);


ALTER TYPE registry.notification_type OWNER TO postgres;

--
-- Name: update_updated_at_column(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.update_updated_at_column() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    NEW.updated_at = CURRENT_TIMESTAMP;
    RETURN NEW;
END;
$$;


ALTER FUNCTION public.update_updated_at_column() OWNER TO postgres;

--
-- Name: clone_schema(text, text, boolean, boolean); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.clone_schema(dest_schema text, source_schema text DEFAULT 'registry'::text, show_details boolean DEFAULT false, include_recs boolean DEFAULT false) RETURNS void
    LANGUAGE plpgsql
    AS $$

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

  -- Likewise a use's holder is the tenant whose site ran it, which may not be this schema's tenant.
  IF to_regclass(quote_ident(dest_schema) || '.metering_events') IS NOT NULL THEN
    EXECUTE 'ALTER TABLE ' || quote_ident(dest_schema) || '.metering_events DROP CONSTRAINT metering_events_holder_tenant_id_fkey';
    EXECUTE 'ALTER TABLE ' || quote_ident(dest_schema) || '.metering_events ADD CONSTRAINT metering_events_holder_tenant_id_fkey FOREIGN KEY (holder_tenant_id) REFERENCES registry.tenants (id)';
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

$$;


ALTER FUNCTION registry.clone_schema(dest_schema text, source_schema text, show_details boolean, include_recs boolean) OWNER TO postgres;

--
-- Name: copy_user(text, uuid, text); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.copy_user(dest_schema text, user_id uuid, source_schema text DEFAULT 'registry'::text) RETURNS void
    LANGUAGE plpgsql
    AS $$

BEGIN
-- Check that source_schema exists
  PERFORM nspname
  FROM pg_namespace
  WHERE nspname = source_schema;
  IF NOT FOUND
  THEN
    RAISE NOTICE 'source schema % does not exist!', source_schema;
    RETURN ;
  END IF;

-- Check that dest_schema exists
  PERFORM nspname
  FROM pg_namespace
  WHERE nspname = dest_schema;
  IF NOT FOUND
  THEN
    RAISE NOTICE 'dest schema % does not exist!', dest_schema;
    RETURN ;
  END IF;

  EXECUTE 'INSERT INTO '|| quote_ident(dest_schema) || '.users SELECT * FROM ' || quote_ident(source_schema) || '.users WHERE id = ' || quote_literal(user_id);

  -- A permission granted in one studio is not carried into another.
  EXECUTE 'UPDATE '|| quote_ident(dest_schema) || '.users SET finances = false WHERE id = ' || quote_literal(user_id);

  -- Also copy user_profiles data
  EXECUTE 'INSERT INTO '|| quote_ident(dest_schema) || '.user_profiles SELECT * FROM ' || quote_ident(source_schema) || '.user_profiles WHERE user_id = ' || quote_literal(user_id);
END

$$;


ALTER FUNCTION registry.copy_user(dest_schema text, user_id uuid, source_schema text) OWNER TO postgres;

--
-- Name: copy_workflow(text, uuid, text); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.copy_workflow(dest_schema text, workflow_id uuid, source_schema text DEFAULT 'registry'::text) RETURNS void
    LANGUAGE plpgsql
    AS $_$
DECLARE
    new_workflow_id uuid;
    old_step_id uuid;
    new_step_id uuid;
    v_first_step text;
BEGIN
    -- Check that source_schema exists
    PERFORM nspname
    FROM pg_namespace
    WHERE nspname = source_schema;
    IF NOT FOUND THEN
        RAISE NOTICE 'Source schema % does not exist!', source_schema;
        RETURN;
    END IF;

    -- Check that dest_schema exists.  Compare against the plain nspname value,
    -- not quote_ident(dest_schema): nspname stores the unquoted schema name
    -- ('user', not '"user"'), so wrapping in quote_ident causes the lookup to
    -- fail for reserved-word schema names, making the function silently return.
    PERFORM nspname
    FROM pg_namespace
    WHERE nspname = dest_schema;
    IF NOT FOUND THEN
        RAISE NOTICE 'Destination schema % does not exist!', dest_schema;
        RETURN;
    END IF;

    -- Get the workflow's first_step value
    EXECUTE 'SELECT first_step FROM ' || quote_ident(source_schema) || '.workflows WHERE id = ' || quote_literal(workflow_id)
    INTO v_first_step;

    IF v_first_step IS NULL THEN
        RAISE NOTICE 'Workflow % has no first_step defined', workflow_id;
    END IF;

    -- Copy the workflow
    EXECUTE 'INSERT INTO ' || quote_ident(dest_schema) || '.workflows (name, slug, description, first_step, roles, public, authored_by, requires_holding)
              SELECT name, slug, description, first_step, roles, public, authored_by, requires_holding
              FROM ' || quote_ident(source_schema) || '.workflows
              WHERE id = ' || quote_literal(workflow_id) || ' RETURNING id'
    INTO new_workflow_id;

    IF new_workflow_id IS NULL THEN
        RAISE NOTICE 'Workflow with ID % does not exist in source schema!', workflow_id;
        RETURN;
    END IF;

    -- Create a temporary table for mapping old to new step IDs
    CREATE TEMP TABLE old_to_new_step_ids (
        old_step_id uuid,
        new_step_id uuid
    );

    -- Track step slugs for verification
    CREATE TEMP TABLE step_slugs (
        step_id uuid,
        slug text
    );

    -- First, copy all workflow steps
    FOR old_step_id IN
        EXECUTE 'SELECT id FROM ' || quote_ident(source_schema) || '.workflow_steps
                 WHERE workflow_id = ' || quote_literal(workflow_id)
    LOOP
        -- Get the step slug
        DECLARE
            v_step_slug text;
        BEGIN
            EXECUTE 'SELECT slug FROM ' || quote_ident(source_schema) || '.workflow_steps WHERE id = ' || quote_literal(old_step_id)
            INTO v_step_slug;

            -- Copy the step
            EXECUTE 'INSERT INTO ' || quote_ident(dest_schema) || '.workflow_steps
                     (workflow_id, slug, description, label, metadata, class, outcome_definition_id)
                     SELECT ' || quote_literal(new_workflow_id) || ', slug, description, label, metadata, class, outcome_definition_id
                     FROM ' || quote_ident(source_schema) || '.workflow_steps
                     WHERE id = ' || quote_literal(old_step_id) || ' RETURNING id'
            INTO new_step_id;

            -- Store mapping and slug information
            INSERT INTO old_to_new_step_ids (old_step_id, new_step_id)
            VALUES (old_step_id, new_step_id);

            INSERT INTO step_slugs (step_id, slug)
            VALUES (new_step_id, v_step_slug);
        END;
    END LOOP;

    -- Update the depends_on relationships
    FOR old_step_id IN
        EXECUTE 'SELECT id FROM ' || quote_ident(source_schema) || '.workflow_steps
                 WHERE workflow_id = ' || quote_literal(workflow_id) || '
                 AND depends_on IS NOT NULL'
    LOOP
        EXECUTE 'UPDATE ' || quote_ident(dest_schema) || '.workflow_steps new_steps
                 SET depends_on = (
                     SELECT new_step_id
                     FROM old_to_new_step_ids
                     WHERE old_step_id = (
                         SELECT depends_on
                         FROM ' || quote_ident(source_schema) || '.workflow_steps
                         WHERE id = ' || quote_literal(old_step_id) || '
                     )
                 )
                 WHERE new_steps.id = (
                     SELECT new_step_id
                     FROM old_to_new_step_ids
                     WHERE old_step_id = ' || quote_literal(old_step_id) || '
                 )';
    END LOOP;

    -- Verify first_step exists and has a matching step
    DECLARE
        v_step_count integer;
    BEGIN
        IF v_first_step IS NOT NULL THEN
            EXECUTE 'SELECT COUNT(*) FROM ' || quote_ident(dest_schema) ||
                    '.workflow_steps WHERE workflow_id = $1 AND slug = $2'
            INTO v_step_count
            USING new_workflow_id, v_first_step;

            IF v_step_count = 0 THEN
                RAISE WARNING 'Workflow %: first_step slug "% has no matching step in destination schema', new_workflow_id, v_first_step;

                -- Create a default landing step if needed
                IF v_first_step = 'landing' THEN
                    EXECUTE 'INSERT INTO ' || quote_ident(dest_schema) || '.workflow_steps ' ||
                            '(workflow_id, slug, description) ' ||
                            'VALUES ($1, $2, $3) RETURNING id'
                    INTO new_step_id
                    USING new_workflow_id, 'landing', 'Default landing page';

                    RAISE NOTICE 'Created default landing step for workflow %', new_workflow_id;
                END IF;
            ELSE
                RAISE NOTICE 'Verified first_step % exists for workflow %', v_first_step, new_workflow_id;
            END IF;
        END IF;
    END;

    -- Clean up
    DROP TABLE old_to_new_step_ids;
    DROP TABLE step_slugs;

    RAISE NOTICE 'Workflow % copied to % schema with ID %', workflow_id, dest_schema, new_workflow_id;
END;
$_$;


ALTER FUNCTION registry.copy_workflow(dest_schema text, workflow_id uuid, source_schema text) OWNER TO postgres;

--
-- Name: entitlement_holder_is_offerer(); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.entitlement_holder_is_offerer() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    IF TG_TABLE_SCHEMA = 'registry'
       AND NEW.holder_tenant_id IS DISTINCT FROM '00000000-0000-0000-0000-000000000000'
       AND EXISTS (SELECT 1 FROM registry.offer_versions
                    WHERE id = NEW.offer_version_id
                      AND conditions @> '[{"kind": "holder_is_offerer"}]')
    THEN
        RAISE EXCEPTION 'offer version % is the platform''s offer to itself (holder_is_offerer): '
                        'only the platform tenant may hold it', NEW.offer_version_id;
    END IF;
    RETURN NEW;
END;
$$;


ALTER FUNCTION registry.entitlement_holder_is_offerer() OWNER TO postgres;

--
-- Name: entitlement_one_platform_term(); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.entitlement_one_platform_term() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    IF TG_TABLE_SCHEMA <> 'registry' OR NEW.holder_tenant_id IS NULL OR NEW.state <> 'active'
       OR NOT EXISTS (SELECT 1 FROM registry.offer_versions v
                        JOIN registry.resources r ON r.id = v.resource_id OR r.id IN
                             (SELECT s.resource_id FROM registry.offer_version_resources s
                               WHERE s.offer_version_id = v.id)
                       WHERE v.id = NEW.offer_version_id AND r.name = 'payment processing')
    THEN
        RETURN NEW;
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended('platform_entitlement:' || NEW.holder_tenant_id, 0));
    IF EXISTS (SELECT 1 FROM registry.entitlements e
                 JOIN registry.offer_versions v ON v.id = e.offer_version_id
                 JOIN registry.resources r ON r.id = v.resource_id OR r.id IN
                      (SELECT s.resource_id FROM registry.offer_version_resources s
                        WHERE s.offer_version_id = v.id)
                WHERE e.holder_tenant_id = NEW.holder_tenant_id AND e.id <> NEW.id
                  AND e.state = 'active' AND r.name = 'payment processing'
                  AND e.in_effect && NEW.in_effect)
    THEN
        RAISE EXCEPTION 'tenant % already holds an active platform entitlement to payment processing '
                        'over %: end it before another begins', NEW.holder_tenant_id, NEW.in_effect;
    END IF;
    RETURN NEW;
END;
$$;


ALTER FUNCTION registry.entitlement_one_platform_term() OWNER TO postgres;

--
-- Name: FUNCTION entitlement_one_platform_term(); Type: COMMENT; Schema: registry; Owner: postgres
--

COMMENT ON FUNCTION registry.entitlement_one_platform_term() IS 'Refuses a second active platform entitlement to payment processing over the same period. Race-safe only under READ COMMITTED: the per-holder advisory lock makes concurrent grants take turns, and the overlap check then needs a fresh snapshot to see the first grant. A REPEATABLE READ or SERIALIZABLE caller keeps the snapshot taken before the lock and can miss it; grant in a READ COMMITTED transaction.';


--
-- Name: entitlement_one_run_right(); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.entitlement_one_run_right() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE
    holder uuid := coalesce(NEW.holder_user_id, NEW.holder_family_member_id, NEW.holder_tenant_id);
    taken text;
BEGIN
    IF TG_TABLE_SCHEMA <> 'registry' OR NEW.state <> 'active' THEN
        RETURN NEW;
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended('run_right:' || holder, 0));
    SELECT r.name INTO taken
      FROM registry.offer_versions nv
      JOIN registry.resources r ON r.name LIKE 'run:%'
       AND (r.id = nv.resource_id OR r.id IN
            (SELECT s.resource_id FROM registry.offer_version_resources s WHERE s.offer_version_id = nv.id))
     WHERE nv.id = NEW.offer_version_id
       AND EXISTS (
           SELECT 1 FROM registry.entitlements e
             JOIN registry.offer_versions v ON v.id = e.offer_version_id
            WHERE coalesce(e.holder_user_id, e.holder_family_member_id, e.holder_tenant_id) = holder
              AND e.id <> NEW.id AND e.state = 'active' AND e.in_effect && NEW.in_effect
              AND (v.resource_id = r.id OR r.id IN
                   (SELECT s.resource_id FROM registry.offer_version_resources s WHERE s.offer_version_id = v.id)))
     LIMIT 1;
    IF taken IS NOT NULL THEN
        RAISE EXCEPTION '% already holds an active run right to % over %: end it before another begins',
            holder, taken, NEW.in_effect;
    END IF;
    RETURN NEW;
END;
$$;


ALTER FUNCTION registry.entitlement_one_run_right() OWNER TO postgres;

--
-- Name: entitlement_stamp(); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.entitlement_stamp() RETURNS trigger
    LANGUAGE plpgsql
    AS $_$
DECLARE
    is_draft boolean;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        IF (NEW.offer_version_id, NEW.payment_plan_id, NEW.offer_id, NEW.plan_kind)
           IS DISTINCT FROM (OLD.offer_version_id, OLD.payment_plan_id, OLD.offer_id, OLD.plan_kind)
        THEN
            RAISE EXCEPTION
                'entitlement % keeps the stamp it was sold under: its offer, '
                'offer version, payment plan and its kind cannot change.', OLD.id;
        END IF;
        IF (NEW.payment_id, NEW.payment_share_cents)
           IS DISTINCT FROM (OLD.payment_id, OLD.payment_share_cents)
        THEN
            RAISE EXCEPTION
                'entitlement % keeps the payment that created it and its share: '
                'the payment link is set only at insert.', OLD.id;
        END IF;
        IF NEW.terms_version IS DISTINCT FROM OLD.terms_version THEN
            RAISE EXCEPTION
                'entitlement % keeps the terms version its booker agreed to: '
                'it is set only at insert.', OLD.id;
        END IF;
        IF NEW.transferred_from_entitlement_id IS DISTINCT FROM OLD.transferred_from_entitlement_id THEN
            RAISE EXCEPTION
                'entitlement % keeps the entitlement it was transferred from: '
                'the transfer link is set only at insert.', OLD.id;
        END IF;
        -- The one move out of an ended state: money that went back after the term
        -- expired it, which keeps when and for how long it was in effect.
        IF OLD.state = 'expired' AND NEW.state IN ('refunded', 'dispute_lost')
           AND (NEW.ended_at, NEW.in_effect) IS NOT DISTINCT FROM (OLD.ended_at, OLD.in_effect)
        THEN
            RETURN NEW;
        END IF;
        -- An ending closes the period at a time already past: a future
        -- ended_at is out of effect at once yet would keep blocking a new phase.
        IF NEW.ended_at IS DISTINCT FROM OLD.ended_at AND NEW.ended_at > clock_timestamp() THEN
            RAISE EXCEPTION
                'entitlement % cannot end at %: that is in the future.', OLD.id, NEW.ended_at;
        END IF;
        -- An active period shortens only by ending (the state moves) or by an
        -- in-place change, which says so for its own transaction; a raw UPDATE
        -- would free the units without ending anything. The setting's name
        -- avoids the schema prefix, which clone_schema strips from a tenant's copy.
        IF OLD.state = 'active' AND NEW.state = 'active' AND NOT NEW.in_effect @> OLD.in_effect
           AND coalesce(current_setting('priceops.period_change', true), '') <> 'on'
        THEN
            RAISE EXCEPTION
                'entitlement % is active: only ending it or an in-place change may shorten its period.', OLD.id;
        END IF;
        IF OLD.state <> 'active'
           AND (NEW.state, NEW.ended_at, NEW.ended_reason, NEW.in_effect)
               IS DISTINCT FROM (OLD.state, OLD.ended_at, OLD.ended_reason, OLD.in_effect)
        THEN
            RAISE EXCEPTION
                'entitlement % ended as % (%): an ended entitlement keeps its first ending.',
                OLD.id, OLD.state, OLD.ended_reason;
        END IF;
        RETURN NEW;
    END IF;
    EXECUTE format('SELECT published_at IS NULL, offer_id FROM %I.offer_versions WHERE id = $1',
                   TG_TABLE_SCHEMA) INTO is_draft, NEW.offer_id USING NEW.offer_version_id;
    -- No such plan leaves the kind NULL, which the plan foreign key refuses.
    EXECUTE format('SELECT kind FROM %I.offer_version_payment_plans
                     WHERE offer_version_id = $1 AND id = $2', TG_TABLE_SCHEMA)
       INTO NEW.plan_kind USING NEW.offer_version_id, NEW.payment_plan_id;
    IF is_draft THEN
        RAISE EXCEPTION 'offer version % is a draft: nothing is sold under it until it is published',
            NEW.offer_version_id;
    END IF;
    RETURN NEW;
END;
$_$;


ALTER FUNCTION registry.entitlement_stamp() OWNER TO postgres;

--
-- Name: entitlement_subscription_guard(); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.entitlement_subscription_guard() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    IF OLD.stripe_subscription_id IS NOT NULL
       AND NEW.stripe_subscription_id IS DISTINCT FROM OLD.stripe_subscription_id
       AND NOT ( OLD.stripe_subscription_ended_at IS NOT NULL
                 AND NEW.stripe_subscription_id IS NOT NULL
                 AND NEW.stripe_subscription_ended_at IS NULL )
    THEN
        RAISE EXCEPTION 'entitlement % keeps the Stripe subscription it was given', OLD.id;
    END IF;
    IF OLD.stripe_subscription_ended_at IS NOT NULL
       AND NEW.stripe_subscription_ended_at IS DISTINCT FROM OLD.stripe_subscription_ended_at
       AND NOT ( NEW.stripe_subscription_ended_at IS NULL
                 AND NEW.stripe_subscription_id IS NOT NULL
                 AND NEW.stripe_subscription_id IS DISTINCT FROM OLD.stripe_subscription_id )
    THEN
        RAISE EXCEPTION 'entitlement % keeps the time its Stripe subscription ended', OLD.id;
    END IF;
    IF NEW.stripe_subscription_ended_at IS NOT NULL AND NEW.stripe_subscription_id IS NULL THEN
        RAISE EXCEPTION 'entitlement % has no Stripe subscription to have ended', OLD.id;
    END IF;
    RETURN NEW;
END;
$$;


ALTER FUNCTION registry.entitlement_subscription_guard() OWNER TO postgres;

--
-- Name: locations_time_zone_known(); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.locations_time_zone_known() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_timezone_names WHERE name = NEW.time_zone) THEN
        RAISE EXCEPTION 'locations.time_zone % is not an IANA time zone name', quote_nullable(NEW.time_zone)
            USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
END;
$$;


ALTER FUNCTION registry.locations_time_zone_known() OWNER TO postgres;

--
-- Name: metering_events_append_only(); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.metering_events_append_only() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'metering_events is append-only: a use is never deleted';
    END IF;
    -- Once Stripe has the event, what Registry says it reported is fixed.
    IF OLD.stripe_reported_at IS NOT NULL AND NEW.stripe_reported_at IS DISTINCT FROM OLD.stripe_reported_at THEN
        RAISE EXCEPTION 'metering_events is append-only: stripe_reported_at cannot change once set';
    END IF;
    IF (to_jsonb(NEW) - ARRAY['stripe_reported_at', 'stripe_report_error',
            'stripe_first_attempt_at', 'stripe_ambiguous', 'stripe_alerted_at'])
       IS DISTINCT FROM
       (to_jsonb(OLD) - ARRAY['stripe_reported_at', 'stripe_report_error',
            'stripe_first_attempt_at', 'stripe_ambiguous', 'stripe_alerted_at'])
    THEN
        RAISE EXCEPTION 'metering_events is append-only: only its stripe_* columns may change';
    END IF;
    RETURN NEW;
END;
$$;


ALTER FUNCTION registry.metering_events_append_only() OWNER TO postgres;

--
-- Name: metering_events_no_truncate(); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.metering_events_no_truncate() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    RAISE EXCEPTION 'metering_events is append-only: it cannot be truncated';
END;
$$;


ALTER FUNCTION registry.metering_events_no_truncate() OWNER TO postgres;

--
-- Name: metering_limits_ok(jsonb, text); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.metering_limits_ok(entries jsonb, scope text) RETURNS boolean
    LANGUAGE plpgsql STABLE
    AS $_$
DECLARE
    e jsonb;
    c jsonb;
    keys text[];
BEGIN
    IF scope NOT IN ('holder', 'everyone') THEN
        RAISE EXCEPTION 'metering_limits_ok: scope is holder or everyone, not %', scope;
    END IF;
    IF jsonb_typeof(entries) IS DISTINCT FROM 'array' THEN RETURN false; END IF;
    FOR e IN SELECT jsonb_array_elements(entries) LOOP
        IF jsonb_typeof(e) <> 'object' THEN RETURN false; END IF;
        SELECT array_agg(k) INTO keys FROM jsonb_object_keys(e) k;
        -- units are a whole number, as the counts they are compared with
        IF jsonb_typeof(e->'units') IS DISTINCT FROM 'number' OR e->>'units' !~ '^[0-9]{1,9}$' THEN
            RETURN false;
        END IF;
        IF scope = 'holder' THEN
            IF NOT keys <@ ARRAY['resource', 'labels', 'units', 'lifted_by', 'per'] THEN RETURN false; END IF;
            -- absent per is per holder
            IF e ? 'per' AND (jsonb_typeof(e->'per') <> 'string' OR e->>'per' NOT IN ('holder', 'entitlement')) THEN
                RETURN false;
            END IF;
            -- only a run is charged to the pack it chose
            IF e->>'per' = 'entitlement' AND e->>'resource' NOT LIKE 'run:%' THEN RETURN false; END IF;
            IF jsonb_typeof(e->'resource') IS DISTINCT FROM 'string' OR e->>'resource' = '' THEN RETURN false; END IF;
            IF e ? 'labels' THEN
                IF jsonb_typeof(e->'labels') <> 'object' THEN RETURN false; END IF;
                IF EXISTS (SELECT 1 FROM jsonb_each(e->'labels') l
                            WHERE jsonb_typeof(l.value) NOT IN ('string', 'number', 'boolean')) THEN RETURN false; END IF;
            END IF;
            IF e ? 'lifted_by' THEN
                IF jsonb_typeof(e->'lifted_by') <> 'array' THEN RETURN false; END IF;
                FOR c IN SELECT jsonb_array_elements(e->'lifted_by') LOOP
                    IF jsonb_typeof(c) <> 'object' OR jsonb_typeof(c->'kind') IS DISTINCT FROM 'string' THEN
                        RETURN false;
                    END IF;
                END LOOP;
            END IF;
        ELSE
            IF NOT keys <@ ARRAY['meter', 'counts', 'period', 'units', 'when_full', 'offer_hold_hours'] THEN RETURN false; END IF;
            IF e->>'meter' IS NULL OR e->>'meter' NOT IN ('email_sends', 'workflow_runs', 'tenant_signups') THEN RETURN false; END IF;
            IF e->'counts' IS DISTINCT FROM '"everyone"'::jsonb THEN RETURN false; END IF;
            IF e->>'when_full' IS NULL OR e->>'when_full' NOT IN ('refuse', 'waitlist') THEN RETURN false; END IF;
            -- absent period is all time
            IF e ? 'period' THEN
                IF jsonb_typeof(e->'period') <> 'object' THEN RETURN false; END IF;
                IF (SELECT array_agg(k ORDER BY k) FROM jsonb_object_keys(e->'period') k) IS DISTINCT FROM ARRAY['kind', 'zone']
                   OR e->'period'->'kind' IS DISTINCT FROM '"day"'::jsonb
                   OR jsonb_typeof(e->'period'->'zone') IS DISTINCT FROM 'string'
                   OR NOT EXISTS (SELECT 1 FROM pg_timezone_names z WHERE z.name = e->'period'->>'zone')
                THEN RETURN false; END IF;
            END IF;
            IF e ? 'offer_hold_hours' OR e->>'when_full' = 'waitlist' THEN
                IF jsonb_typeof(e->'offer_hold_hours') IS DISTINCT FROM 'number'
                   OR e->>'offer_hold_hours' !~ '^[1-9][0-9]{0,3}$' THEN RETURN false; END IF;
            END IF;
        END IF;
    END LOOP;
    RETURN true;
END;
$_$;


ALTER FUNCTION registry.metering_limits_ok(entries jsonb, scope text) OWNER TO postgres;

--
-- Name: offer_version_immutable(); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.offer_version_immutable() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    IF OLD.published_at IS NULL THEN
        RETURN CASE TG_OP WHEN 'DELETE' THEN OLD ELSE NEW END;
    END IF;
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION
            'offer_versions rows are append-only once published (offer % version %): '
            'a published version cannot be deleted.',
            OLD.offer_id, OLD.version;
    END IF;
    IF ( to_jsonb(NEW) - 'superseded_at' ) IS DISTINCT FROM ( to_jsonb(OLD) - 'superseded_at' )
       OR ( OLD.superseded_at IS NOT NULL AND NEW.superseded_at IS DISTINCT FROM OLD.superseded_at )
    THEN
        RAISE EXCEPTION
            'offer_versions rows are immutable once published (offer % version %): '
            'publish a new version instead. Only superseded_at may change, and only once.',
            OLD.offer_id, OLD.version;
    END IF;
    RETURN NEW;
END;
$$;


ALTER FUNCTION registry.offer_version_immutable() OWNER TO postgres;

--
-- Name: offer_version_instalments_need_missed_payment(); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.offer_version_instalments_need_missed_payment() RETURNS trigger
    LANGUAGE plpgsql
    AS $_$
DECLARE
    has_instalments boolean;
BEGIN
    IF NEW.published_at IS NULL OR NEW.policies ? 'missed_payment' THEN RETURN NULL; END IF;
    EXECUTE format(
        'SELECT EXISTS (SELECT 1 FROM %I.offer_version_payment_plans
                         WHERE offer_version_id = $1 AND kind = ''instalments'')',
        TG_TABLE_SCHEMA) INTO has_instalments USING NEW.id;
    IF has_instalments THEN
        RAISE EXCEPTION 'offer % version % offers instalments and has no missed_payment policy',
            NEW.offer_id, NEW.version USING ERRCODE = 'check_violation';
    END IF;
    RETURN NULL;
END;
$_$;


ALTER FUNCTION registry.offer_version_instalments_need_missed_payment() OWNER TO postgres;

--
-- Name: offer_version_meters_guard(); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.offer_version_meters_guard() RETURNS trigger
    LANGUAGE plpgsql
    AS $_$
DECLARE
    old_version uuid;
    new_version uuid;
    v record;
BEGIN
    IF TG_OP = 'UPDATE'
       AND (to_jsonb(NEW) - ARRAY['stripe_meter_id', 'stripe_price_id'])
           = (to_jsonb(OLD) - ARRAY['stripe_meter_id', 'stripe_price_id'])
       AND (OLD.stripe_meter_id IS NULL OR NEW.stripe_meter_id IS NOT DISTINCT FROM OLD.stripe_meter_id)
       AND (OLD.stripe_price_id IS NULL OR NEW.stripe_price_id IS NOT DISTINCT FROM OLD.stripe_price_id)
    THEN
        RETURN NEW;
    END IF;
    IF TG_OP <> 'INSERT' THEN old_version := OLD.offer_version_id; END IF;
    IF TG_OP <> 'DELETE' THEN new_version := NEW.offer_version_id; END IF;
    FOR v IN EXECUTE format(
        'SELECT offer_id, version, published_at FROM %I.offer_versions WHERE id IN ($1, $2) FOR SHARE',
        TG_TABLE_SCHEMA) USING old_version, new_version
    LOOP
        IF v.published_at IS NOT NULL THEN
            RAISE EXCEPTION
                'offer % version % is published: its meters cannot be added, changed or removed. '
                'Publish a new version instead.', v.offer_id, v.version;
        END IF;
    END LOOP;
    RETURN CASE TG_OP WHEN 'DELETE' THEN OLD ELSE NEW END;
END;
$_$;


ALTER FUNCTION registry.offer_version_meters_guard() OWNER TO postgres;

--
-- Name: offer_version_meters_no_truncate(); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.offer_version_meters_no_truncate() RETURNS trigger
    LANGUAGE plpgsql
    AS $_$
DECLARE
    published boolean;
BEGIN
    EXECUTE format(
        'SELECT EXISTS (SELECT 1 FROM %1$I.offer_version_meters m
                          JOIN %1$I.offer_versions v ON v.id = m.offer_version_id
                         WHERE v.published_at IS NOT NULL)', TG_TABLE_SCHEMA) INTO published;
    IF published THEN
        RAISE EXCEPTION 'offer_version_meters holds the meters of a published offer version: '
                        'it cannot be truncated. Publish a new version instead.';
    END IF;
    RETURN NULL;
END;
$_$;


ALTER FUNCTION registry.offer_version_meters_no_truncate() OWNER TO postgres;

--
-- Name: offer_version_payment_plan_immutable(); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.offer_version_payment_plan_immutable() RETURNS trigger
    LANGUAGE plpgsql
    AS $_$
DECLARE
    old_version uuid;
    new_version uuid;
    v record;
BEGIN
    IF TG_OP <> 'INSERT' THEN old_version := OLD.offer_version_id; END IF;
    IF TG_OP <> 'DELETE' THEN new_version := NEW.offer_version_id; END IF;
    -- FOR SHARE, so a concurrent publish waits for this change, or this one
    -- sees it. It locks only rows returned, so a draft is filtered out below.
    FOR v IN EXECUTE format(
        'SELECT offer_id, version, published_at FROM %I.offer_versions
          WHERE id IN ($1, $2) FOR SHARE', TG_TABLE_SCHEMA)
        USING old_version, new_version
    LOOP
        CONTINUE WHEN v.published_at IS NULL;
        RAISE EXCEPTION
            'offer % version % is published: its payment plans cannot be '
            'added, changed or removed. Publish a new version instead.',
            v.offer_id, v.version;
    END LOOP;
    RETURN CASE TG_OP WHEN 'DELETE' THEN OLD ELSE NEW END;
END;
$_$;


ALTER FUNCTION registry.offer_version_payment_plan_immutable() OWNER TO postgres;

--
-- Name: offer_version_requires_payment_plan(); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.offer_version_requires_payment_plan() RETURNS trigger
    LANGUAGE plpgsql
    AS $_$
DECLARE
    has_plan boolean;
BEGIN
    IF NEW.published_at IS NULL THEN RETURN NULL; END IF;
    EXECUTE format(
        'SELECT EXISTS (SELECT 1 FROM %I.offer_version_payment_plans WHERE offer_version_id = $1)',
        TG_TABLE_SCHEMA) INTO has_plan USING NEW.id;
    IF NOT has_plan THEN
        RAISE EXCEPTION 'offer % version % has no payment plan and cannot be published',
            NEW.offer_id, NEW.version;
    END IF;
    RETURN NULL;
END;
$_$;


ALTER FUNCTION registry.offer_version_requires_payment_plan() OWNER TO postgres;

--
-- Name: offer_version_requires_purchase(); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.offer_version_requires_purchase() RETURNS trigger
    LANGUAGE plpgsql
    AS $_$
DECLARE
    has_set boolean;
BEGIN
    IF NEW.published_at IS NULL THEN RETURN NULL; END IF;
    EXECUTE format(
        'SELECT EXISTS (SELECT 1 FROM %I.offer_version_resources WHERE offer_version_id = $1)',
        TG_TABLE_SCHEMA) INTO has_set USING NEW.id;
    IF num_nonnulls(NEW.resource_id, NEW.class_project_id) + has_set::int = 0 THEN
        RAISE EXCEPTION 'offer % version % buys nothing and cannot be published',
            NEW.offer_id, NEW.version;
    END IF;
    IF num_nonnulls(NEW.resource_id, NEW.class_project_id) + has_set::int > 1 THEN
        RAISE EXCEPTION 'offer % version % buys a set and a resource or class: it may buy only one',
            NEW.offer_id, NEW.version;
    END IF;
    RETURN NULL;
END;
$_$;


ALTER FUNCTION registry.offer_version_requires_purchase() OWNER TO postgres;

--
-- Name: offer_version_resource_set_guard(); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.offer_version_resource_set_guard() RETURNS trigger
    LANGUAGE plpgsql
    AS $_$
DECLARE
    old_version uuid;
    new_version uuid;
    v record;
BEGIN
    IF TG_OP <> 'INSERT' THEN old_version := OLD.offer_version_id; END IF;
    IF TG_OP <> 'DELETE' THEN new_version := NEW.offer_version_id; END IF;
    FOR v IN EXECUTE format(
        'SELECT id, offer_id, version, published_at, resource_id, class_project_id
           FROM %I.offer_versions WHERE id IN ($1, $2) FOR SHARE', TG_TABLE_SCHEMA)
        USING old_version, new_version
    LOOP
        IF v.published_at IS NOT NULL THEN
            RAISE EXCEPTION
                'offer % version % is published: the resources it buys cannot be '
                'added, changed or removed. Publish a new version instead.',
                v.offer_id, v.version;
        END IF;
        IF v.id = new_version AND num_nonnulls(v.resource_id, v.class_project_id) > 0 THEN
            RAISE EXCEPTION
                'offer % version % buys one resource or a class: it cannot also buy a set',
                v.offer_id, v.version;
        END IF;
    END LOOP;
    RETURN CASE TG_OP WHEN 'DELETE' THEN OLD ELSE NEW END;
END;
$_$;


ALTER FUNCTION registry.offer_version_resource_set_guard() OWNER TO postgres;

--
-- Name: offer_version_resources_no_truncate(); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.offer_version_resources_no_truncate() RETURNS trigger
    LANGUAGE plpgsql
    AS $_$
DECLARE
    published boolean;
BEGIN
    EXECUTE format(
        'SELECT EXISTS (SELECT 1 FROM %1$I.offer_version_resources s
                          JOIN %1$I.offer_versions v ON v.id = s.offer_version_id
                         WHERE v.published_at IS NOT NULL)', TG_TABLE_SCHEMA) INTO published;
    IF published THEN
        RAISE EXCEPTION 'offer_version_resources holds the set of a published offer version: '
                        'it cannot be truncated. Publish a new version instead.';
    END IF;
    RETURN NULL;
END;
$_$;


ALTER FUNCTION registry.offer_version_resources_no_truncate() OWNER TO postgres;

--
-- Name: offer_versions_keep_platform_offer(); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.offer_versions_keep_platform_offer() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    IF TG_TABLE_SCHEMA <> 'registry'
       OR NOT EXISTS (SELECT 1 FROM registry.offer_versions v
                        JOIN registry.resources r ON r.id = v.resource_id OR r.id IN
                             (SELECT s.resource_id FROM registry.offer_version_resources s
                               WHERE s.offer_version_id = v.id)
                        JOIN registry.offer_version_payment_plans p
                          ON p.offer_version_id = v.id AND p.kind = 'percentage_of_sales'
                       WHERE v.id = OLD.id AND r.name = 'payment processing'
                         AND NOT v.conditions @> '[{"kind": "holder_is_offerer"}]')
    THEN
        RETURN NULL;
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended('platform_offer_to_tenants', 0));
    IF NOT EXISTS (SELECT 1 FROM registry.offer_versions v
                     JOIN registry.resources r ON r.id = v.resource_id OR r.id IN
                          (SELECT s.resource_id FROM registry.offer_version_resources s
                            WHERE s.offer_version_id = v.id)
                     JOIN registry.offer_version_payment_plans p
                       ON p.offer_version_id = v.id AND p.kind = 'percentage_of_sales'
                    WHERE r.name = 'payment processing'
                      AND v.published_at IS NOT NULL AND v.superseded_at IS NULL
                      AND NOT v.conditions @> '[{"kind": "holder_is_offerer"}]')
    THEN
        RAISE EXCEPTION 'retiring offer version % leaves no current published platform offer to tenants: '
                        'signup could grant none. Publish one on payment processing with a '
                        'percentage-of-sales plan first', OLD.id;
    END IF;
    RETURN NULL;
END;
$$;


ALTER FUNCTION registry.offer_versions_keep_platform_offer() OWNER TO postgres;

--
-- Name: payment_offer_version_stamp(); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.payment_offer_version_stamp() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    IF OLD.offer_version_id IS NOT NULL
       AND NEW.offer_version_id IS DISTINCT FROM OLD.offer_version_id THEN
        RAISE EXCEPTION
            'payment % keeps the offer version it was sold under: its stamp cannot change.', OLD.id;
    END IF;
    RETURN NEW;
END;
$$;


ALTER FUNCTION registry.payment_offer_version_stamp() OWNER TO postgres;

--
-- Name: registry_holds_run_right(text); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.registry_holds_run_right(wf_slug text) RETURNS void
    LANGUAGE plpgsql
    AS $$
DECLARE
    run_resource uuid;
    run_offer    uuid := md5('workflow-run-entitlements/offer/' || wf_slug)::uuid;
    run_version  uuid := md5('workflow-run-entitlements/version/' || wf_slug)::uuid;
BEGIN
    IF (SELECT count(*) FROM registry.resources WHERE name = 'run:' || wf_slug) > 1 THEN
        RAISE EXCEPTION 'cannot record the run right to %: more than one run:% resource', wf_slug, wf_slug;
    END IF;
    SELECT id INTO run_resource FROM registry.resources WHERE name = 'run:' || wf_slug;

    IF run_resource IS NOT NULL AND EXISTS (
        SELECT 1 FROM registry.entitlements e
          JOIN registry.offer_versions v ON v.id = e.offer_version_id
         WHERE e.holder_tenant_id = '00000000-0000-0000-0000-000000000000'
           AND e.state = 'active' AND e.in_effect @> now()
           AND (v.resource_id = run_resource OR run_resource IN
                (SELECT s.resource_id FROM registry.offer_version_resources s WHERE s.offer_version_id = v.id)))
    THEN
        RETURN;
    END IF;

    IF run_resource IS NULL THEN
        run_resource := md5('workflow-run-entitlements/resource/' || wf_slug)::uuid;
        INSERT INTO registry.resources (id, name, kind) VALUES (run_resource, 'run:' || wf_slug, 'unbounded');
    END IF;
    INSERT INTO registry.offers (id, name) VALUES (run_offer, 'Platform run ' || wf_slug)
        ON CONFLICT (id) DO NOTHING;
    -- A published version's plans are immutable, so its rows are written once.
    IF NOT EXISTS (SELECT 1 FROM registry.offer_versions WHERE id = run_version) THEN
        INSERT INTO registry.offer_versions
            (id, offer_id, version, resource_id, price_cents, units_per_acceptance, per_booking_cap,
             policies, conditions)
        VALUES (run_version, run_offer, 1, run_resource, 0, 1, 1,
                '{"refund": {"kind": "none"}, "expiry": {"kind": "never"}}', '[{"kind": "holder_is_offerer"}]');
        INSERT INTO registry.offer_version_payment_plans (offer_version_id, id, kind)
        VALUES (run_version, 'one_time', 'one_time');
        UPDATE registry.offer_versions SET published_at = now() WHERE id = run_version;
    END IF;
    INSERT INTO registry.entitlements (id, holder_tenant_id, offer_version_id, payment_plan_id, in_effect)
    VALUES (md5('workflow-run-entitlements/entitlement/' || wf_slug)::uuid,
            '00000000-0000-0000-0000-000000000000', run_version, 'one_time', tstzrange(now(), NULL, '[)'))
        ON CONFLICT (id) DO NOTHING;
END;
$$;


ALTER FUNCTION registry.registry_holds_run_right(wf_slug text) OWNER TO postgres;

--
-- Name: resources_keep_platform_offer_name(); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.resources_keep_platform_offer_name() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    IF TG_TABLE_SCHEMA = 'registry'
       AND EXISTS (SELECT 1 FROM registry.offer_versions v
                     JOIN registry.offer_version_payment_plans p
                       ON p.offer_version_id = v.id AND p.kind = 'percentage_of_sales'
                    WHERE (v.resource_id = OLD.id OR OLD.id IN
                           (SELECT s.resource_id FROM registry.offer_version_resources s
                             WHERE s.offer_version_id = v.id))
                      AND v.published_at IS NOT NULL AND v.superseded_at IS NULL
                      AND NOT v.conditions @> '[{"kind": "holder_is_offerer"}]')
    THEN
        RAISE EXCEPTION 'resource % is what the current platform offer to tenants is for: signup finds it '
                        'by the name payment processing, so it keeps that name', OLD.id;
    END IF;
    RETURN NULL;
END;
$$;


ALTER FUNCTION registry.resources_keep_platform_offer_name() OWNER TO postgres;

--
-- Name: resources_name_unique(); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.resources_name_unique() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    IF TG_TABLE_SCHEMA = 'registry' THEN
        -- Two inserts of one name take turns, so the second sees the first.
        PERFORM pg_advisory_xact_lock(hashtextextended('registry.resources:' || NEW.name, 0));
        IF EXISTS (SELECT 1 FROM registry.resources r WHERE r.name = NEW.name AND r.id <> NEW.id) THEN
            RAISE EXCEPTION 'duplicate key value violates unique constraint "resources_registry_name_key": registry already has a resource named "%"', NEW.name
                USING ERRCODE = 'unique_violation';
        END IF;
    END IF;
    RETURN NEW;
END;
$$;


ALTER FUNCTION registry.resources_name_unique() OWNER TO postgres;

--
-- Name: session_day_has_no_occurrence(); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.session_day_has_no_occurrence() RETURNS trigger
    LANGUAGE plpgsql
    AS $_$
DECLARE
    clash boolean;
    day   uuid;
BEGIN
    IF TG_TABLE_NAME = 'resources' THEN
        day := NEW.event_id;
        EXECUTE format('SELECT EXISTS (SELECT 1 FROM %I.events WHERE id = $1 AND session_resource_id IS NOT NULL)',
                       TG_TABLE_SCHEMA) INTO clash USING NEW.event_id;
    ELSE
        day := NEW.id;
        EXECUTE format('SELECT EXISTS (SELECT 1 FROM %I.resources WHERE event_id = $1)', TG_TABLE_SCHEMA)
            INTO clash USING NEW.id;
        clash := clash AND NEW.session_resource_id IS NOT NULL;
    END IF;
    IF clash THEN
        RAISE EXCEPTION 'event % is a session''s day, so it has no occurrence resource', day
            USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
END;
$_$;


ALTER FUNCTION registry.session_day_has_no_occurrence() OWNER TO postgres;

--
-- Name: sync_tenant_code(); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.sync_tenant_code() RETURNS text[]
    LANGUAGE plpgsql
    AS $$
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
$$;


ALTER FUNCTION registry.sync_tenant_code() OWNER TO postgres;

--
-- Name: tenant_domains_updated_at(); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.tenant_domains_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    NEW.updated_at = now();
    RETURN NEW;
END;
$$;


ALTER FUNCTION registry.tenant_domains_updated_at() OWNER TO postgres;

--
-- Name: update_updated_at_column(); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.update_updated_at_column() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    NEW.updated_at = now();
    RETURN NEW;
END;
$$;


ALTER FUNCTION registry.update_updated_at_column() OWNER TO postgres;

--
-- Name: workflow_registry_run_right(); Type: FUNCTION; Schema: registry; Owner: postgres
--

CREATE FUNCTION registry.workflow_registry_run_right() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    IF TG_TABLE_SCHEMA = 'registry' THEN
        PERFORM registry.registry_holds_run_right(NEW.slug);
    END IF;
    RETURN NEW;
END;
$$;


ALTER FUNCTION registry.workflow_registry_run_right() OWNER TO postgres;

SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: launch_rate_marker_metadata; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.launch_rate_marker_metadata (
    id uuid,
    metadata jsonb
);


ALTER TABLE public.launch_rate_marker_metadata OWNER TO postgres;

--
-- Name: old_after_school_shapes; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.old_after_school_shapes (
    schema_name text NOT NULL,
    seq integer NOT NULL,
    statement text NOT NULL
);


ALTER TABLE public.old_after_school_shapes OWNER TO postgres;

--
-- Name: TABLE old_after_school_shapes; Type: COMMENT; Schema: public; Owner: postgres
--

COMMENT ON TABLE public.old_after_school_shapes IS 'The DDL that rebuilds the dropped old after-school tables, per schema; drop-old-after-school-tables'' revert replays it and drops this.';


--
-- Name: removed_free_platform_plan; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.removed_free_platform_plan (
    id uuid,
    session_id uuid,
    plan_scope character varying(20),
    plan_name text,
    plan_type text,
    pricing_model_type character varying(50),
    currency text,
    requirements jsonb,
    pricing_configuration jsonb,
    metadata jsonb,
    created_at timestamp with time zone,
    updated_at timestamp with time zone,
    amount_cents integer,
    plan_family_id uuid,
    version integer,
    superseded_at timestamp with time zone
);


ALTER TABLE public.removed_free_platform_plan OWNER TO postgres;

--
-- Name: retired_platform_plans; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.retired_platform_plans (
    id uuid,
    session_id uuid,
    plan_scope character varying(20),
    plan_name text,
    plan_type text,
    pricing_model_type character varying(50),
    currency text,
    requirements jsonb,
    pricing_configuration jsonb,
    metadata jsonb,
    created_at timestamp with time zone,
    updated_at timestamp with time zone,
    amount_cents integer,
    plan_family_id uuid,
    version integer,
    superseded_at timestamp with time zone
);


ALTER TABLE public.retired_platform_plans OWNER TO postgres;

--
-- Name: api_keys; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.api_keys (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    key_hash text NOT NULL,
    key_prefix text NOT NULL,
    name text NOT NULL,
    scopes bigint DEFAULT 0 NOT NULL,
    expires_at timestamp with time zone,
    last_used_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now()
);


ALTER TABLE registry.api_keys OWNER TO postgres;

--
-- Name: entitlement_past_due_invoices; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.entitlement_past_due_invoices (
    entitlement_id uuid NOT NULL,
    invoice_id text NOT NULL,
    failed_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT entitlement_past_due_invoices_invoice_id_check CHECK ((invoice_id <> ''::text))
);


ALTER TABLE registry.entitlement_past_due_invoices OWNER TO postgres;

--
-- Name: entitlement_refunds; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.entitlement_refunds (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    entitlement_id uuid NOT NULL,
    amount_cents integer NOT NULL,
    stripe_refund_id text NOT NULL,
    recorded_at timestamp with time zone DEFAULT now() NOT NULL,
    payment_id uuid,
    CONSTRAINT entitlement_refunds_amount_cents_check CHECK ((amount_cents > 0))
);


ALTER TABLE registry.entitlement_refunds OWNER TO postgres;

--
-- Name: entitlement_requests; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.entitlement_requests (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    entitlement_id uuid NOT NULL,
    kind text NOT NULL,
    workflow_run_id uuid NOT NULL,
    outcome jsonb NOT NULL,
    state text DEFAULT 'pending'::text NOT NULL,
    requested_by uuid NOT NULL,
    decided_by uuid,
    decided_at timestamp with time zone,
    note text,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT entitlement_requests_decided CHECK (((num_nonnulls(decided_by, decided_at) =
CASE state
    WHEN 'pending'::text THEN 0
    WHEN 'moot'::text THEN 1
    ELSE 2
END) AND ((state <> 'moot'::text) OR (decided_at IS NOT NULL)))),
    CONSTRAINT entitlement_requests_kind_check CHECK ((kind = ANY (ARRAY['refund'::text, 'change'::text]))),
    CONSTRAINT entitlement_requests_outcome_check CHECK ((jsonb_typeof(outcome) = 'object'::text)),
    CONSTRAINT entitlement_requests_state_check CHECK ((state = ANY (ARRAY['pending'::text, 'approved'::text, 'declined'::text, 'moot'::text])))
);


ALTER TABLE registry.entitlement_requests OWNER TO postgres;

--
-- Name: entitlement_units; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.entitlement_units (
    entitlement_id uuid NOT NULL,
    resource_id uuid NOT NULL,
    unit integer NOT NULL,
    CONSTRAINT entitlement_units_unit_check CHECK ((unit > 0))
);


ALTER TABLE registry.entitlement_units OWNER TO postgres;

--
-- Name: entitlement_uses; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.entitlement_uses (
    entitlement_id uuid NOT NULL,
    occurrence_id uuid NOT NULL,
    recorded_by uuid,
    recorded_at timestamp with time zone DEFAULT now() NOT NULL,
    event_id uuid NOT NULL,
    mark text DEFAULT 'present'::text NOT NULL,
    credit_entitlement_id uuid,
    CONSTRAINT entitlement_uses_credit_only_absent CHECK (((credit_entitlement_id IS NULL) OR (mark = 'absent'::text))),
    CONSTRAINT entitlement_uses_mark CHECK ((mark = ANY (ARRAY['present'::text, 'absent'::text])))
);


ALTER TABLE registry.entitlement_uses OWNER TO postgres;

--
-- Name: entitlements; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.entitlements (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    holder_user_id uuid,
    holder_family_member_id uuid,
    holder_tenant_id uuid,
    payer_user_id uuid,
    offer_version_id uuid NOT NULL,
    payment_plan_id text NOT NULL,
    in_effect tstzrange NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    offer_id uuid NOT NULL,
    plan_kind text,
    state text DEFAULT 'active'::text NOT NULL,
    ended_at timestamp with time zone,
    ended_reason text,
    payment_id uuid,
    payment_share_cents integer,
    terms_version text,
    past_due_since timestamp with time zone,
    transferred_from_entitlement_id uuid,
    stripe_subscription_id text,
    stripe_subscription_ended_at timestamp with time zone,
    CONSTRAINT entitlements_child_has_payer CHECK (((holder_family_member_id IS NULL) OR (payer_user_id IS NOT NULL))),
    CONSTRAINT entitlements_ending_check CHECK (
CASE
    WHEN (state = 'active'::text) THEN ((ended_at IS NULL) AND (ended_reason IS NULL))
    ELSE ((ended_at IS NOT NULL) AND (ended_reason IS NOT NULL) AND (NOT (in_effect && tstzrange(ended_at, NULL::timestamp with time zone))))
END),
    CONSTRAINT entitlements_in_effect_check CHECK (
CASE
    WHEN isempty(in_effect) THEN (state <> 'active'::text)
    ELSE ((NOT lower_inf(in_effect)) AND lower_inc(in_effect) AND (NOT upper_inc(in_effect)))
END),
    CONSTRAINT entitlements_one_holder CHECK ((num_nonnulls(holder_user_id, holder_family_member_id, holder_tenant_id) = 1)),
    CONSTRAINT entitlements_payer_not_holder CHECK ((payer_user_id <> holder_user_id)),
    CONSTRAINT entitlements_payment_share_check CHECK ((((payment_id IS NULL) = (payment_share_cents IS NULL)) AND (COALESCE(payment_share_cents, 0) >= 0))),
    CONSTRAINT entitlements_state_check CHECK ((state = ANY (ARRAY['active'::text, 'expired'::text, 'refunded'::text, 'dispute_lost'::text, 'unpaid'::text, 'transferred'::text]))),
    CONSTRAINT entitlements_terms_version_check CHECK ((terms_version <> ''::text)),
    CONSTRAINT entitlements_transferred_from_check CHECK ((transferred_from_entitlement_id <> id))
);


ALTER TABLE registry.entitlements OWNER TO postgres;

--
-- Name: events; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.events (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    "time" timestamp with time zone NOT NULL,
    duration integer DEFAULT 0 NOT NULL,
    location_id uuid NOT NULL,
    project_id uuid NOT NULL,
    teacher_id uuid NOT NULL,
    metadata jsonb,
    notes text,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    min_age integer,
    max_age integer,
    capacity integer,
    event_type text DEFAULT 'class'::text,
    status text DEFAULT 'draft'::text,
    session_resource_id uuid,
    CONSTRAINT events_status_check CHECK ((status = ANY (ARRAY['draft'::text, 'published'::text, 'closed'::text])))
);


ALTER TABLE registry.events OWNER TO postgres;

--
-- Name: family_members; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.family_members (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    family_id uuid NOT NULL,
    child_name text NOT NULL,
    birth_date date NOT NULL,
    grade text,
    medical_info jsonb DEFAULT '{}'::jsonb NOT NULL,
    emergency_contact jsonb,
    notes text,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL
);


ALTER TABLE registry.family_members OWNER TO postgres;

--
-- Name: holds; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.holds (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    resource_id uuid NOT NULL,
    units integer NOT NULL,
    workflow_run_id uuid NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    state text DEFAULT 'held'::text NOT NULL,
    placed_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    lifetime interval,
    CONSTRAINT holds_state_check CHECK ((state = ANY (ARRAY['held'::text, 'converted'::text, 'released'::text]))),
    CONSTRAINT holds_units_check CHECK ((units > 0))
);


ALTER TABLE registry.holds OWNER TO postgres;

--
-- Name: locations; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.locations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    slug text NOT NULL,
    address_info jsonb DEFAULT '{}'::jsonb NOT NULL,
    metadata jsonb,
    notes text,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    address_street text,
    address_city text,
    address_state text,
    address_zip text,
    capacity integer,
    contact_info jsonb,
    facilities jsonb,
    latitude numeric(10,8),
    longitude numeric(11,8),
    contact_person_id uuid,
    time_zone text NOT NULL,
    CONSTRAINT valid_address_info CHECK ((jsonb_typeof(address_info) = 'object'::text))
);


ALTER TABLE registry.locations OWNER TO postgres;

--
-- Name: magic_link_tokens; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.magic_link_tokens (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    token_hash text NOT NULL,
    purpose text NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    consumed_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now(),
    verified_at timestamp with time zone,
    code_tries integer DEFAULT 0 NOT NULL,
    CONSTRAINT magic_link_tokens_purpose_check CHECK ((purpose = ANY (ARRAY['login'::text, 'invite'::text, 'recovery'::text, 'verify_email'::text])))
);


ALTER TABLE registry.magic_link_tokens OWNER TO postgres;

--
-- Name: message_recipients; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.message_recipients (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    message_id uuid NOT NULL,
    recipient_id uuid NOT NULL,
    recipient_type text DEFAULT 'parent'::text NOT NULL,
    delivered_at timestamp with time zone,
    read_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT message_recipients_recipient_type_check CHECK ((recipient_type = ANY (ARRAY['parent'::text, 'teacher'::text, 'admin'::text])))
);


ALTER TABLE registry.message_recipients OWNER TO postgres;

--
-- Name: message_templates; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.message_templates (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    subject_template text NOT NULL,
    body_template text NOT NULL,
    message_type text NOT NULL,
    scope text NOT NULL,
    variables jsonb DEFAULT '{}'::jsonb,
    created_by uuid NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT message_templates_message_type_check CHECK ((message_type = ANY (ARRAY['announcement'::text, 'update'::text, 'emergency'::text]))),
    CONSTRAINT message_templates_scope_check CHECK ((scope = ANY (ARRAY['program'::text, 'session'::text, 'child-specific'::text, 'location'::text, 'tenant-wide'::text])))
);


ALTER TABLE registry.message_templates OWNER TO postgres;

--
-- Name: messages; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.messages (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    sender_id uuid NOT NULL,
    subject text NOT NULL,
    body text NOT NULL,
    message_type text NOT NULL,
    scope text NOT NULL,
    scope_id uuid,
    scheduled_for timestamp with time zone,
    sent_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    cancelled_at timestamp with time zone,
    CONSTRAINT messages_cancel_only_scheduled CHECK (((cancelled_at IS NULL) OR ((scheduled_for IS NOT NULL) AND (sent_at IS NULL)))),
    CONSTRAINT messages_message_type_check CHECK ((message_type = ANY (ARRAY['announcement'::text, 'update'::text, 'emergency'::text]))),
    CONSTRAINT messages_scope_check CHECK ((scope = ANY (ARRAY['program'::text, 'session'::text, 'child-specific'::text, 'location'::text, 'tenant-wide'::text])))
);


ALTER TABLE registry.messages OWNER TO postgres;

--
-- Name: metering_events; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.metering_events (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    entitlement_id uuid,
    holder_tenant_id uuid NOT NULL,
    resource_id uuid,
    reason text,
    meter_key text NOT NULL,
    quantity integer NOT NULL,
    labels jsonb DEFAULT '{}'::jsonb NOT NULL,
    occurred_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    source_kind text NOT NULL,
    source_id uuid NOT NULL,
    backfilled boolean DEFAULT false NOT NULL,
    stripe_reported_at timestamp with time zone,
    stripe_report_error text,
    stripe_first_attempt_at timestamp with time zone,
    stripe_ambiguous boolean DEFAULT false NOT NULL,
    stripe_alerted_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT metering_events_backfilled_unreported CHECK (((NOT backfilled) OR (stripe_reported_at IS NULL))),
    CONSTRAINT metering_events_labels_check CHECK ((jsonb_typeof(labels) = 'object'::text)),
    CONSTRAINT metering_events_meter_key_check CHECK ((meter_key = ANY (ARRAY['email_sends'::text, 'workflow_runs'::text, 'tenant_signups'::text, 'connector_tool_calls'::text]))),
    CONSTRAINT metering_events_no_resource_reason CHECK (((resource_id IS NULL) = (NOT (reason IS DISTINCT FROM 'no_resource'::text)))),
    CONSTRAINT metering_events_quantity_check CHECK ((quantity > 0)),
    CONSTRAINT metering_events_reason_check CHECK ((reason = ANY (ARRAY['no_entitlement'::text, 'no_resource'::text]))),
    CONSTRAINT metering_events_reason_iff_ungranted CHECK (((entitlement_id IS NULL) = (reason IS NOT NULL))),
    CONSTRAINT metering_events_source_kind_check CHECK ((source_kind = ANY (ARRAY['notification'::text, 'workflow_run'::text, 'tenant'::text, 'mcp_tool_call'::text])))
);


ALTER TABLE registry.metering_events OWNER TO postgres;

--
-- Name: notifications; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.notifications (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid,
    type registry.notification_type NOT NULL,
    channel registry.notification_channel NOT NULL,
    subject text NOT NULL,
    message text NOT NULL,
    metadata jsonb DEFAULT '{}'::jsonb,
    sent_at timestamp with time zone,
    read_at timestamp with time zone,
    failed_at timestamp with time zone,
    failure_reason text,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    to_email text,
    to_name text,
    CONSTRAINT notifications_one_recipient CHECK ((num_nonnulls(user_id, to_email) = 1))
);


ALTER TABLE registry.notifications OWNER TO postgres;

--
-- Name: oauth_authorization_codes; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.oauth_authorization_codes (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    code_hash text NOT NULL,
    client_id uuid NOT NULL,
    user_id uuid NOT NULL,
    tenant_id uuid NOT NULL,
    redirect_uri text NOT NULL,
    code_challenge text NOT NULL,
    scopes text[] NOT NULL,
    resource text NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    consumed_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


ALTER TABLE registry.oauth_authorization_codes OWNER TO postgres;

--
-- Name: oauth_clients; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.oauth_clients (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    client_name text NOT NULL,
    redirect_uris text[] NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT oauth_clients_client_name_check CHECK (((length(client_name) >= 1) AND (length(client_name) <= 200))),
    CONSTRAINT oauth_clients_redirect_uris_check CHECK (((cardinality(redirect_uris) >= 1) AND (cardinality(redirect_uris) <= 10))),
    CONSTRAINT oauth_clients_redirect_uris_check1 CHECK ((char_length(array_to_string(redirect_uris, ' '::text)) <= (((2000 * cardinality(redirect_uris)) + cardinality(redirect_uris)) - 1)))
);


ALTER TABLE registry.oauth_clients OWNER TO postgres;

--
-- Name: oauth_tokens; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.oauth_tokens (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    token_hash text NOT NULL,
    kind text NOT NULL,
    grant_id uuid NOT NULL,
    client_id uuid NOT NULL,
    user_id uuid NOT NULL,
    tenant_id uuid NOT NULL,
    scopes text[] NOT NULL,
    resource text NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    rotated_at timestamp with time zone,
    revoked_at timestamp with time zone,
    last_used_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT oauth_tokens_check CHECK (((rotated_at IS NULL) OR (kind = 'refresh'::text))),
    CONSTRAINT oauth_tokens_kind_check CHECK ((kind = ANY (ARRAY['access'::text, 'refresh'::text])))
);


ALTER TABLE registry.oauth_tokens OWNER TO postgres;

--
-- Name: offer_version_meters; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.offer_version_meters (
    offer_version_id uuid NOT NULL,
    meter_key text NOT NULL,
    labels jsonb DEFAULT '{}'::jsonb NOT NULL,
    unit_price_cents integer NOT NULL,
    currency text NOT NULL,
    stripe_meter_id text,
    stripe_price_id text,
    CONSTRAINT offer_version_meters_currency_check CHECK ((currency ~ '^[a-z]{3}$'::text)),
    CONSTRAINT offer_version_meters_labels_check CHECK ((jsonb_typeof(labels) = 'object'::text)),
    CONSTRAINT offer_version_meters_meter_key_check CHECK ((meter_key = ANY (ARRAY['email_sends'::text, 'workflow_runs'::text, 'tenant_signups'::text]))),
    CONSTRAINT offer_version_meters_unit_price_cents_check CHECK ((unit_price_cents >= 0))
);


ALTER TABLE registry.offer_version_meters OWNER TO postgres;

--
-- Name: offer_version_payment_plans; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.offer_version_payment_plans (
    offer_version_id uuid NOT NULL,
    id text NOT NULL,
    kind text NOT NULL,
    fraction numeric,
    count integer,
    cadence text,
    surcharge_pct numeric,
    CONSTRAINT offer_version_payment_plans_cadence_check CHECK ((cadence = ANY (ARRAY['weekly'::text, 'monthly'::text, 'quarterly'::text]))),
    CONSTRAINT offer_version_payment_plans_count_check CHECK (((count >= 2) AND (count <= 52))),
    CONSTRAINT offer_version_payment_plans_fraction_check CHECK (((fraction >= (0)::numeric) AND (fraction <= (1)::numeric) AND (scale(fraction) <= 4))),
    CONSTRAINT offer_version_payment_plans_fraction_matches_kind CHECK (((kind = 'percentage_of_sales'::text) = (fraction IS NOT NULL))),
    CONSTRAINT offer_version_payment_plans_id_check CHECK ((id <> ''::text)),
    CONSTRAINT offer_version_payment_plans_instalments_fields CHECK (
CASE
    WHEN (kind = 'instalments'::text) THEN ((count IS NOT NULL) AND (cadence IS NOT NULL))
    ELSE ((count IS NULL) AND (cadence IS NULL) AND (surcharge_pct IS NULL))
END),
    CONSTRAINT offer_version_payment_plans_kind_check CHECK ((kind = ANY (ARRAY['one_time'::text, 'percentage_of_sales'::text, 'instalments'::text]))),
    CONSTRAINT offer_version_payment_plans_surcharge_pct_check CHECK (((surcharge_pct >= (0)::numeric) AND (surcharge_pct <= (100)::numeric) AND (scale(surcharge_pct) <= 2)))
);


ALTER TABLE registry.offer_version_payment_plans OWNER TO postgres;

--
-- Name: offer_version_resources; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.offer_version_resources (
    offer_version_id uuid NOT NULL,
    resource_id uuid NOT NULL
);


ALTER TABLE registry.offer_version_resources OWNER TO postgres;

--
-- Name: offer_versions; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.offer_versions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    offer_id uuid NOT NULL,
    version integer NOT NULL,
    resource_id uuid,
    published_at timestamp with time zone,
    superseded_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    price_cents integer NOT NULL,
    currency text DEFAULT 'usd'::text NOT NULL,
    units_per_acceptance integer NOT NULL,
    per_booking_cap integer NOT NULL,
    policies jsonb DEFAULT '{}'::jsonb NOT NULL,
    conditions jsonb DEFAULT '[]'::jsonb NOT NULL,
    class_project_id uuid,
    CONSTRAINT offer_versions_allowances_shape CHECK (((NOT (policies ? 'allowances'::text)) OR registry.metering_limits_ok((policies -> 'allowances'::text), 'holder'::text))),
    CONSTRAINT offer_versions_buys_resource_or_class CHECK ((num_nonnulls(resource_id, class_project_id) <= 1)),
    CONSTRAINT offer_versions_conditions_array CHECK ((jsonb_typeof(conditions) = 'array'::text)),
    CONSTRAINT offer_versions_currency_check CHECK ((currency ~ '^[a-z]{3}$'::text)),
    CONSTRAINT offer_versions_missed_payment_kind_check CHECK (((NOT (policies ? 'missed_payment'::text)) OR (COALESCE((policies #>> '{missed_payment,kind}'::text[]), ''::text) = ANY (ARRAY['keep_and_owe'::text, 'end'::text, 'grace'::text])))),
    CONSTRAINT offer_versions_per_booking_cap_check CHECK ((per_booking_cap > 0)),
    CONSTRAINT offer_versions_policies_object CHECK ((jsonb_typeof(policies) = 'object'::text)),
    CONSTRAINT offer_versions_price_cents_check CHECK ((price_cents >= 0)),
    CONSTRAINT offer_versions_published_states_refund CHECK (((published_at IS NULL) OR (policies ? 'refund'::text))),
    CONSTRAINT offer_versions_refund_kind_check CHECK (((NOT (policies ? 'refund'::text)) OR (COALESCE((policies #>> '{refund,kind}'::text[]), ''::text) = ANY (ARRAY['none'::text, 'full_until_cutoff'::text, 'keep_fee_with_admin_exception'::text])))),
    CONSTRAINT offer_versions_superseded_only_if_published CHECK (((superseded_at IS NULL) OR (published_at IS NOT NULL))),
    CONSTRAINT offer_versions_units_per_acceptance_check CHECK ((units_per_acceptance > 0)),
    CONSTRAINT offer_versions_version_check CHECK ((version > 0))
);


ALTER TABLE registry.offer_versions OWNER TO postgres;

--
-- Name: offers; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.offers (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    removed_at timestamp with time zone
);


ALTER TABLE registry.offers OWNER TO postgres;

--
-- Name: outcome_definitions; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.outcome_definitions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    description text,
    schema jsonb NOT NULL,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL
);


ALTER TABLE registry.outcome_definitions OWNER TO postgres;

--
-- Name: passkeys; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.passkeys (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    credential_id bytea NOT NULL,
    public_key bytea NOT NULL,
    sign_count bigint DEFAULT 0 NOT NULL,
    device_name text,
    created_at timestamp with time zone DEFAULT now(),
    last_used_at timestamp with time zone
);


ALTER TABLE registry.passkeys OWNER TO postgres;

--
-- Name: payments; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.payments (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    currency character varying(3) DEFAULT 'USD'::character varying,
    status character varying(50) DEFAULT 'pending'::character varying NOT NULL,
    stripe_payment_intent_id character varying(255),
    stripe_payment_method_id character varying(255),
    metadata jsonb DEFAULT '{}'::jsonb,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    updated_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    completed_at timestamp with time zone,
    error_message text,
    amount_cents integer DEFAULT 0 NOT NULL,
    refund_owed_cents integer DEFAULT 0 NOT NULL,
    refunded_cents integer DEFAULT 0 NOT NULL,
    refund_seq integer DEFAULT 0 NOT NULL,
    refund_increments jsonb DEFAULT '[]'::jsonb NOT NULL,
    instalment_seq integer,
    instalment_count integer,
    due_date date,
    stripe_schedule_id text,
    platform_fee_cents integer,
    platform_fee_refunded_cents integer,
    platform_offer_version_id uuid,
    platform_payment_plan_id text,
    offer_version_id uuid,
    entitlement_id uuid,
    CONSTRAINT payments_instalment_pair CHECK ((((instalment_seq IS NULL) AND (instalment_count IS NULL)) OR ((instalment_seq IS NOT NULL) AND (instalment_count IS NOT NULL) AND (instalment_seq >= 1) AND (instalment_seq <= instalment_count) AND (instalment_count > 1)))),
    CONSTRAINT payments_platform_fee_cents_check CHECK (((platform_fee_cents IS NULL) OR (platform_fee_cents >= 0))),
    CONSTRAINT payments_platform_fee_refunded_cents_check CHECK (((platform_fee_refunded_cents IS NULL) OR (platform_fee_refunded_cents >= 0))),
    CONSTRAINT payments_refund_increments_cents_integer CHECK ((NOT jsonb_path_exists(refund_increments, '$[*]."cents"?(@ != @.floor() || @.type() != "number")'::jsonpath))),
    CONSTRAINT payments_refund_increments_is_array CHECK ((jsonb_typeof(refund_increments) = 'array'::text)),
    CONSTRAINT payments_refund_owed_cents_check CHECK ((refund_owed_cents >= 0)),
    CONSTRAINT payments_refund_seq_check CHECK ((refund_seq >= 0)),
    CONSTRAINT payments_refund_total_check CHECK (((refund_owed_cents + refunded_cents) <= amount_cents)),
    CONSTRAINT payments_refunded_cents_check CHECK ((refunded_cents >= 0)),
    CONSTRAINT payments_status_check CHECK (((status)::text = ANY ((ARRAY['pending'::character varying, 'processing'::character varying, 'completed'::character varying, 'failed'::character varying, 'refund_pending'::character varying, 'refunded'::character varying, 'partially_refunded'::character varying, 'cancelled'::character varying])::text[])))
);


ALTER TABLE registry.payments OWNER TO postgres;

--
-- Name: COLUMN payments.platform_fee_cents; Type: COMMENT; Schema: registry; Owner: postgres
--

COMMENT ON COLUMN registry.payments.platform_fee_cents IS 'Application fee Stripe reported taking on this charge, in cents. NULL means not recorded: a charge made before this column existed, or one with no destination account. Never derived from a rate -- see #427.';


--
-- Name: COLUMN payments.platform_fee_refunded_cents; Type: COMMENT; Schema: registry; Owner: postgres
--

COMMENT ON COLUMN registry.payments.platform_fee_refunded_cents IS 'Of platform_fee_cents, what Stripe reports returned (application_fee.refunded amount_refunded). NULL means none reported. Raised, never lowered.';


--
-- Name: COLUMN payments.platform_offer_version_id; Type: COMMENT; Schema: registry; Owner: postgres
--

COMMENT ON COLUMN registry.payments.platform_offer_version_id IS 'The platform offer version (registry.offer_versions) the fee above was taken under, from the tenant''s platform entitlement when the payment was created. Not a foreign key: offer versions live in registry, and a superseded version still priced the charge.';


--
-- Name: COLUMN payments.platform_payment_plan_id; Type: COMMENT; Schema: registry; Owner: postgres
--

COMMENT ON COLUMN registry.payments.platform_payment_plan_id IS 'Which of that version''s payment plans the tenant accepted; with the version, the whole stamp.';


--
-- Name: COLUMN payments.offer_version_id; Type: COMMENT; Schema: registry; Owner: postgres
--

COMMENT ON COLUMN registry.payments.offer_version_id IS 'The offer version this charge was sold under, in this schema. Fixed once set.';


--
-- Name: platform_settings; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.platform_settings (
    key text NOT NULL,
    value text,
    description text NOT NULL,
    default_note text NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_by uuid
);


ALTER TABLE registry.platform_settings OWNER TO postgres;

--
-- Name: COLUMN platform_settings.value; Type: COMMENT; Schema: registry; Owner: postgres
--

COMMENT ON COLUMN registry.platform_settings.value IS 'NULL means not set: the code default applies. Distinct from any value the key accepts.';


--
-- Name: program_types; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.program_types (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    slug text NOT NULL,
    name text NOT NULL,
    config jsonb DEFAULT '{}'::jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL
);


ALTER TABLE registry.program_types OWNER TO postgres;

--
-- Name: projects; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.projects (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    slug text NOT NULL,
    metadata jsonb,
    notes text,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    program_type_slug text,
    status text DEFAULT 'draft'::text,
    seats_per_occurrence integer,
    CONSTRAINT projects_seats_per_occurrence_check CHECK ((seats_per_occurrence >= 0)),
    CONSTRAINT projects_status_check CHECK ((status = ANY (ARRAY['draft'::text, 'published'::text, 'closed'::text])))
);


ALTER TABLE registry.projects OWNER TO postgres;

--
-- Name: resources; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.resources (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    kind text NOT NULL,
    capacity integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    event_id uuid,
    waitlist jsonb DEFAULT '{"kind": "none"}'::jsonb NOT NULL,
    limits jsonb DEFAULT '[]'::jsonb NOT NULL,
    CONSTRAINT resources_capacity_matches_kind CHECK ((((kind = 'finite'::text) AND (capacity IS NOT NULL) AND (capacity >= 0)) OR ((kind = 'unbounded'::text) AND (capacity IS NULL)))),
    CONSTRAINT resources_kind_check CHECK ((kind = ANY (ARRAY['finite'::text, 'unbounded'::text]))),
    CONSTRAINT resources_limits_shape CHECK (registry.metering_limits_ok(limits, 'everyone'::text)),
    CONSTRAINT resources_occurrence_is_finite CHECK (((event_id IS NULL) OR (kind = 'finite'::text))),
    CONSTRAINT resources_waitlist_kind CHECK (((waitlist = '{"kind": "none"}'::jsonb) OR ((waitlist = jsonb_build_object('kind', 'queue', 'offer_hold_hours', (waitlist -> 'offer_hold_hours'::text))) AND (jsonb_typeof((waitlist -> 'offer_hold_hours'::text)) = 'number'::text) AND ((waitlist ->> 'offer_hold_hours'::text) ~ '^[1-9][0-9]{0,3}$'::text)))),
    CONSTRAINT resources_waitlist_queue_is_finite CHECK ((((waitlist ->> 'kind'::text) = 'none'::text) OR (kind = 'finite'::text)))
);


ALTER TABLE registry.resources OWNER TO postgres;

--
-- Name: subscription_events; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.subscription_events (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    tenant_id uuid,
    stripe_event_id text NOT NULL,
    event_type text NOT NULL,
    event_data jsonb NOT NULL,
    processed_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    processing_status text DEFAULT 'pending'::text,
    CONSTRAINT subscription_events_processing_status_check CHECK ((processing_status = ANY (ARRAY['pending'::text, 'processed'::text, 'failed'::text])))
);


ALTER TABLE registry.subscription_events OWNER TO postgres;

--
-- Name: templates; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.templates (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    slug text NOT NULL,
    content text NOT NULL,
    metadata jsonb,
    notes text,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now()
);


ALTER TABLE registry.templates OWNER TO postgres;

--
-- Name: tenant_brands; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.tenant_brands (
    tenant_id uuid NOT NULL,
    display_name text,
    accent_color text,
    logo bytea,
    logo_type text,
    logo_sha256 text,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_by uuid,
    CONSTRAINT tenant_brands_accent_color_check CHECK (((accent_color IS NULL) OR (accent_color ~ '^#[0-9a-f]{6}$'::text))),
    CONSTRAINT tenant_brands_display_name_check CHECK (((display_name IS NULL) OR ((length(btrim(display_name)) >= 1) AND (length(btrim(display_name)) <= 80)))),
    CONSTRAINT tenant_brands_logo_check CHECK (((logo IS NULL) OR (octet_length(logo) <= 262144))),
    CONSTRAINT tenant_brands_logo_sha256_check CHECK (((logo_sha256 IS NULL) OR (logo_sha256 ~ '^[0-9a-f]{64}$'::text))),
    CONSTRAINT tenant_brands_logo_triple CHECK ((((logo IS NULL) = (logo_type IS NULL)) AND ((logo IS NULL) = (logo_sha256 IS NULL)))),
    CONSTRAINT tenant_brands_logo_type_check CHECK (((logo_type IS NULL) OR (logo_type = ANY (ARRAY['image/svg+xml'::text, 'image/png'::text, 'image/webp'::text]))))
);


ALTER TABLE registry.tenant_brands OWNER TO postgres;

--
-- Name: tenant_domains; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.tenant_domains (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    tenant_id uuid NOT NULL,
    domain text NOT NULL,
    status text DEFAULT 'pending'::text NOT NULL,
    is_primary boolean DEFAULT false NOT NULL,
    render_domain_id text,
    verification_error text,
    verified_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now(),
    CONSTRAINT tenant_domains_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'verified'::text, 'failed'::text])))
);


ALTER TABLE registry.tenant_domains OWNER TO postgres;

--
-- Name: tenant_profiles; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.tenant_profiles (
    tenant_id uuid NOT NULL,
    description text,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    billing_email text,
    billing_phone text,
    billing_address jsonb,
    organization_type text
);


ALTER TABLE registry.tenant_profiles OWNER TO postgres;

--
-- Name: tenant_users; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.tenant_users (
    tenant_id uuid NOT NULL,
    user_id uuid NOT NULL,
    is_primary boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    role text DEFAULT 'parent'::text NOT NULL,
    CONSTRAINT check_tenant_user_role CHECK ((role = ANY (ARRAY['parent'::text, 'student'::text, 'staff'::text, 'admin'::text])))
);


ALTER TABLE registry.tenant_users OWNER TO postgres;

--
-- Name: tenants; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.tenants (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    slug text NOT NULL,
    created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP,
    canonical_domain text,
    magic_link_expiry_hours integer DEFAULT 1,
    stripe_connect_account_id text,
    stripe_charges_enabled boolean DEFAULT false NOT NULL,
    stripe_details_submitted boolean DEFAULT false NOT NULL,
    created_from_ip inet,
    stripe_customer_id text,
    message_reach text,
    CONSTRAINT tenants_message_reach_known CHECK (((message_reach IS NULL) OR (message_reach = ANY (ARRAY['payers'::text, 'attendees'::text, 'payers_and_attendees'::text])))),
    CONSTRAINT tenants_slug_is_lowercase CHECK ((slug = lower(slug)))
);


ALTER TABLE registry.tenants OWNER TO postgres;

--
-- Name: COLUMN tenants.magic_link_expiry_hours; Type: COMMENT; Schema: registry; Owner: postgres
--

COMMENT ON COLUMN registry.tenants.magic_link_expiry_hours IS 'How long a magic link stays redeemable, in hours. Default 1 (#450): the link is a credential and it sits in a mailbox. Registry::DAO::MagicLinkToken and Registry::DAO::Tenant carry the same default as a fallback; t/dao/magic-link-expiry-default.t asserts the three agree.';


--
-- Name: COLUMN tenants.created_from_ip; Type: COMMENT; Schema: registry; Owner: postgres
--

COMMENT ON COLUMN registry.tenants.created_from_ip IS 'Client address that provisioned this tenant; NULL for tenants created before this column, by CLI, or by tests. Used to rate limit provisioning.';


--
-- Name: COLUMN tenants.message_reach; Type: COMMENT; Schema: registry; Owner: postgres
--

COMMENT ON COLUMN registry.tenants.message_reach IS 'Whom program and session messages reach: payers, attendees or payers_and_attendees; NULL means payers_and_attendees. A sender may narrow it for one message.';


--
-- Name: theme_pages; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.theme_pages (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    page text NOT NULL,
    source text NOT NULL,
    base_version integer NOT NULL,
    saved_by uuid NOT NULL,
    saved_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT theme_pages_base_version_check CHECK ((base_version > 0))
);


ALTER TABLE registry.theme_pages OWNER TO postgres;

--
-- Name: theme_settings; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.theme_settings (
    only_row boolean DEFAULT true NOT NULL,
    version integer NOT NULL,
    is_own boolean DEFAULT false NOT NULL,
    CONSTRAINT theme_settings_only_row_check CHECK (only_row),
    CONSTRAINT theme_settings_version_check CHECK ((version > 0))
);


ALTER TABLE registry.theme_settings OWNER TO postgres;

--
-- Name: user_preferences; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.user_preferences (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    preference_key text NOT NULL,
    preference_value jsonb DEFAULT '{}'::jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP NOT NULL
);


ALTER TABLE registry.user_preferences OWNER TO postgres;

--
-- Name: user_profiles; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.user_profiles (
    user_id uuid NOT NULL,
    email text NOT NULL,
    name text NOT NULL,
    phone text,
    data jsonb,
    created_at timestamp with time zone DEFAULT now()
);


ALTER TABLE registry.user_profiles OWNER TO postgres;

--
-- Name: users; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.users (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    username text NOT NULL,
    passhash text,
    created_at timestamp with time zone DEFAULT now(),
    birth_date date,
    user_type text DEFAULT 'parent'::text,
    grade text,
    email_verified_at timestamp with time zone,
    invite_pending boolean DEFAULT false,
    deactivated_at timestamp with time zone,
    finances boolean DEFAULT false NOT NULL,
    CONSTRAINT check_user_type CHECK ((user_type = ANY (ARRAY['parent'::text, 'student'::text, 'staff'::text, 'admin'::text])))
);


ALTER TABLE registry.users OWNER TO postgres;

--
-- Name: waitlist_entries; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.waitlist_entries (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    resource_id uuid NOT NULL,
    family_member_id uuid,
    payer_user_id uuid,
    joined_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    state text DEFAULT 'waiting'::text NOT NULL,
    hold_id uuid,
    workflow_run_id uuid,
    offered_at timestamp with time zone,
    name text,
    email text,
    studio_name text,
    place_day date,
    offer_expires_at timestamp with time zone,
    offer_token_hash text,
    tenant_id uuid,
    CONSTRAINT waitlist_entries_offer_is_held CHECK (((state <> 'offered'::text) OR ((family_member_id IS NOT NULL) AND (num_nonnulls(hold_id, workflow_run_id, offered_at) = 3)) OR ((family_member_id IS NULL) AND (num_nonnulls(offered_at, place_day, offer_expires_at, offer_token_hash) = 4)))),
    CONSTRAINT waitlist_entries_one_holder_kind CHECK ((((family_member_id IS NOT NULL) AND (payer_user_id IS NOT NULL) AND (num_nonnulls(name, email, studio_name) = 0)) OR ((family_member_id IS NULL) AND (payer_user_id IS NULL) AND (num_nonnulls(name, email, studio_name) = 3)))),
    CONSTRAINT waitlist_entries_state_check CHECK ((state = ANY (ARRAY['waiting'::text, 'offered'::text, 'accepted'::text, 'lapsed'::text, 'left'::text])))
);


ALTER TABLE registry.waitlist_entries OWNER TO postgres;

--
-- Name: webhook_events; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.webhook_events (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    stripe_event_id text NOT NULL,
    event_type text,
    received_at timestamp with time zone DEFAULT now() NOT NULL,
    processed_at timestamp with time zone,
    account text,
    tenant_id uuid,
    payload jsonb
);


ALTER TABLE registry.webhook_events OWNER TO postgres;

--
-- Name: workflow_run_steps; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.workflow_run_steps (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    run_id uuid NOT NULL,
    step text NOT NULL,
    processed_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    person_id uuid,
    client_id uuid,
    job text,
    outcome text NOT NULL,
    CONSTRAINT workflow_run_steps_outcome_check CHECK ((outcome = ANY (ARRAY['moved'::text, 'stayed'::text, 'refused'::text, 'failed'::text])))
);


ALTER TABLE registry.workflow_run_steps OWNER TO postgres;

--
-- Name: workflow_runs; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.workflow_runs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    workflow_id uuid NOT NULL,
    latest_step_id uuid,
    continuation_id uuid,
    user_id uuid,
    data jsonb,
    created_at timestamp with time zone DEFAULT now()
);


ALTER TABLE registry.workflow_runs OWNER TO postgres;

--
-- Name: workflow_steps; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.workflow_steps (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    slug text NOT NULL,
    description text,
    workflow_id uuid NOT NULL,
    template_id uuid,
    metadata jsonb,
    depends_on uuid,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now(),
    class text DEFAULT 'Registry::DAO::WorkflowStep'::text NOT NULL,
    outcome_definition_id uuid,
    label text
);


ALTER TABLE registry.workflow_steps OWNER TO postgres;

--
-- Name: COLUMN workflow_steps.label; Type: COMMENT; Schema: registry; Owner: postgres
--

COMMENT ON COLUMN registry.workflow_steps.label IS 'User-facing name for this step, shown in the workflow progress indicator. NULL means none written: callers fall back to description, then to the slug. Distinct from description, which is a developer note shown in the CLI.';


--
-- Name: workflows; Type: TABLE; Schema: registry; Owner: postgres
--

CREATE TABLE registry.workflows (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    slug text NOT NULL,
    name text NOT NULL,
    description text,
    first_step text DEFAULT 'landing'::text,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now(),
    roles text[],
    public boolean DEFAULT false NOT NULL,
    authored_by text DEFAULT "current_schema"() NOT NULL,
    disabled_at timestamp with time zone,
    requires_holding text
);


ALTER TABLE registry.workflows OWNER TO postgres;

--
-- Name: changes; Type: TABLE; Schema: sqitch; Owner: postgres
--

CREATE TABLE sqitch.changes (
    change_id text NOT NULL,
    script_hash text,
    change text NOT NULL,
    project text NOT NULL,
    note text DEFAULT ''::text NOT NULL,
    committed_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    committer_name text NOT NULL,
    committer_email text NOT NULL,
    planned_at timestamp with time zone NOT NULL,
    planner_name text NOT NULL,
    planner_email text NOT NULL
);


ALTER TABLE sqitch.changes OWNER TO postgres;

--
-- Name: TABLE changes; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON TABLE sqitch.changes IS 'Tracks the changes currently deployed to the database.';


--
-- Name: COLUMN changes.change_id; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.changes.change_id IS 'Change primary key.';


--
-- Name: COLUMN changes.script_hash; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.changes.script_hash IS 'Deploy script SHA-1 hash.';


--
-- Name: COLUMN changes.change; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.changes.change IS 'Name of a deployed change.';


--
-- Name: COLUMN changes.project; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.changes.project IS 'Name of the Sqitch project to which the change belongs.';


--
-- Name: COLUMN changes.note; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.changes.note IS 'Description of the change.';


--
-- Name: COLUMN changes.committed_at; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.changes.committed_at IS 'Date the change was deployed.';


--
-- Name: COLUMN changes.committer_name; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.changes.committer_name IS 'Name of the user who deployed the change.';


--
-- Name: COLUMN changes.committer_email; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.changes.committer_email IS 'Email address of the user who deployed the change.';


--
-- Name: COLUMN changes.planned_at; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.changes.planned_at IS 'Date the change was added to the plan.';


--
-- Name: COLUMN changes.planner_name; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.changes.planner_name IS 'Name of the user who planed the change.';


--
-- Name: COLUMN changes.planner_email; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.changes.planner_email IS 'Email address of the user who planned the change.';


--
-- Name: dependencies; Type: TABLE; Schema: sqitch; Owner: postgres
--

CREATE TABLE sqitch.dependencies (
    change_id text NOT NULL,
    type text NOT NULL,
    dependency text NOT NULL,
    dependency_id text,
    CONSTRAINT dependencies_check CHECK ((((type = 'require'::text) AND (dependency_id IS NOT NULL)) OR ((type = 'conflict'::text) AND (dependency_id IS NULL))))
);


ALTER TABLE sqitch.dependencies OWNER TO postgres;

--
-- Name: TABLE dependencies; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON TABLE sqitch.dependencies IS 'Tracks the currently satisfied dependencies.';


--
-- Name: COLUMN dependencies.change_id; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.dependencies.change_id IS 'ID of the depending change.';


--
-- Name: COLUMN dependencies.type; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.dependencies.type IS 'Type of dependency.';


--
-- Name: COLUMN dependencies.dependency; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.dependencies.dependency IS 'Dependency name.';


--
-- Name: COLUMN dependencies.dependency_id; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.dependencies.dependency_id IS 'Change ID the dependency resolves to.';


--
-- Name: events; Type: TABLE; Schema: sqitch; Owner: postgres
--

CREATE TABLE sqitch.events (
    event text NOT NULL,
    change_id text NOT NULL,
    change text NOT NULL,
    project text NOT NULL,
    note text DEFAULT ''::text NOT NULL,
    requires text[] DEFAULT '{}'::text[] NOT NULL,
    conflicts text[] DEFAULT '{}'::text[] NOT NULL,
    tags text[] DEFAULT '{}'::text[] NOT NULL,
    committed_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    committer_name text NOT NULL,
    committer_email text NOT NULL,
    planned_at timestamp with time zone NOT NULL,
    planner_name text NOT NULL,
    planner_email text NOT NULL,
    CONSTRAINT events_event_check CHECK ((event = ANY (ARRAY['deploy'::text, 'revert'::text, 'fail'::text, 'merge'::text])))
);


ALTER TABLE sqitch.events OWNER TO postgres;

--
-- Name: TABLE events; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON TABLE sqitch.events IS 'Contains full history of all deployment events.';


--
-- Name: COLUMN events.event; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.events.event IS 'Type of event.';


--
-- Name: COLUMN events.change_id; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.events.change_id IS 'Change ID.';


--
-- Name: COLUMN events.change; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.events.change IS 'Change name.';


--
-- Name: COLUMN events.project; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.events.project IS 'Name of the Sqitch project to which the change belongs.';


--
-- Name: COLUMN events.note; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.events.note IS 'Description of the change.';


--
-- Name: COLUMN events.requires; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.events.requires IS 'Array of the names of required changes.';


--
-- Name: COLUMN events.conflicts; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.events.conflicts IS 'Array of the names of conflicting changes.';


--
-- Name: COLUMN events.tags; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.events.tags IS 'Tags associated with the change.';


--
-- Name: COLUMN events.committed_at; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.events.committed_at IS 'Date the event was committed.';


--
-- Name: COLUMN events.committer_name; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.events.committer_name IS 'Name of the user who committed the event.';


--
-- Name: COLUMN events.committer_email; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.events.committer_email IS 'Email address of the user who committed the event.';


--
-- Name: COLUMN events.planned_at; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.events.planned_at IS 'Date the event was added to the plan.';


--
-- Name: COLUMN events.planner_name; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.events.planner_name IS 'Name of the user who planed the change.';


--
-- Name: COLUMN events.planner_email; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.events.planner_email IS 'Email address of the user who plan planned the change.';


--
-- Name: projects; Type: TABLE; Schema: sqitch; Owner: postgres
--

CREATE TABLE sqitch.projects (
    project text NOT NULL,
    uri text,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    creator_name text NOT NULL,
    creator_email text NOT NULL
);


ALTER TABLE sqitch.projects OWNER TO postgres;

--
-- Name: TABLE projects; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON TABLE sqitch.projects IS 'Sqitch projects deployed to this database.';


--
-- Name: COLUMN projects.project; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.projects.project IS 'Unique Name of a project.';


--
-- Name: COLUMN projects.uri; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.projects.uri IS 'Optional project URI';


--
-- Name: COLUMN projects.created_at; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.projects.created_at IS 'Date the project was added to the database.';


--
-- Name: COLUMN projects.creator_name; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.projects.creator_name IS 'Name of the user who added the project.';


--
-- Name: COLUMN projects.creator_email; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.projects.creator_email IS 'Email address of the user who added the project.';


--
-- Name: releases; Type: TABLE; Schema: sqitch; Owner: postgres
--

CREATE TABLE sqitch.releases (
    version real NOT NULL,
    installed_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    installer_name text NOT NULL,
    installer_email text NOT NULL
);


ALTER TABLE sqitch.releases OWNER TO postgres;

--
-- Name: TABLE releases; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON TABLE sqitch.releases IS 'Sqitch registry releases.';


--
-- Name: COLUMN releases.version; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.releases.version IS 'Version of the Sqitch registry.';


--
-- Name: COLUMN releases.installed_at; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.releases.installed_at IS 'Date the registry release was installed.';


--
-- Name: COLUMN releases.installer_name; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.releases.installer_name IS 'Name of the user who installed the registry release.';


--
-- Name: COLUMN releases.installer_email; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.releases.installer_email IS 'Email address of the user who installed the registry release.';


--
-- Name: tags; Type: TABLE; Schema: sqitch; Owner: postgres
--

CREATE TABLE sqitch.tags (
    tag_id text NOT NULL,
    tag text NOT NULL,
    project text NOT NULL,
    change_id text NOT NULL,
    note text DEFAULT ''::text NOT NULL,
    committed_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    committer_name text NOT NULL,
    committer_email text NOT NULL,
    planned_at timestamp with time zone NOT NULL,
    planner_name text NOT NULL,
    planner_email text NOT NULL
);


ALTER TABLE sqitch.tags OWNER TO postgres;

--
-- Name: TABLE tags; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON TABLE sqitch.tags IS 'Tracks the tags currently applied to the database.';


--
-- Name: COLUMN tags.tag_id; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.tags.tag_id IS 'Tag primary key.';


--
-- Name: COLUMN tags.tag; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.tags.tag IS 'Project-unique tag name.';


--
-- Name: COLUMN tags.project; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.tags.project IS 'Name of the Sqitch project to which the tag belongs.';


--
-- Name: COLUMN tags.change_id; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.tags.change_id IS 'ID of last change deployed before the tag was applied.';


--
-- Name: COLUMN tags.note; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.tags.note IS 'Description of the tag.';


--
-- Name: COLUMN tags.committed_at; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.tags.committed_at IS 'Date the tag was applied to the database.';


--
-- Name: COLUMN tags.committer_name; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.tags.committer_name IS 'Name of the user who applied the tag.';


--
-- Name: COLUMN tags.committer_email; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.tags.committer_email IS 'Email address of the user who applied the tag.';


--
-- Name: COLUMN tags.planned_at; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.tags.planned_at IS 'Date the tag was added to the plan.';


--
-- Name: COLUMN tags.planner_name; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.tags.planner_name IS 'Name of the user who planed the tag.';


--
-- Name: COLUMN tags.planner_email; Type: COMMENT; Schema: sqitch; Owner: postgres
--

COMMENT ON COLUMN sqitch.tags.planner_email IS 'Email address of the user who planned the tag.';


--
-- Data for Name: launch_rate_marker_metadata; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.launch_rate_marker_metadata (id, metadata) FROM stdin;
2a54be7c-f7e6-45cd-8047-930ddad650bc	{"default": false, "featured": true, "launch_rate": true, "display_order": 1}
\.


--
-- Data for Name: old_after_school_shapes; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.old_after_school_shapes (schema_name, seq, statement) FROM stdin;
registry	1	CREATE OR REPLACE FUNCTION registry.get_next_waitlist_position(p_session_id uuid)\n RETURNS integer\n LANGUAGE plpgsql\nAS $function$\nBEGIN\n    RETURN COALESCE(\n        (SELECT MAX(position) + 1 FROM waitlist \n         WHERE session_id = p_session_id AND status = 'waiting'),\n        1\n    );\nEND;\n$function$\n
registry	2	CREATE OR REPLACE FUNCTION registry.pricing_plan_family_default()\n RETURNS trigger\n LANGUAGE plpgsql\nAS $function$\nBEGIN\n    IF NEW.plan_family_id IS NULL THEN\n        NEW.plan_family_id := NEW.id;\n    END IF;\n    RETURN NEW;\nEND;\n$function$\n
registry	3	CREATE OR REPLACE FUNCTION registry.pricing_plan_terms_immutable()\n RETURNS trigger\n LANGUAGE plpgsql\nAS $function$\nBEGIN\n    IF ( to_jsonb(NEW) - 'superseded_at' - 'updated_at' )\n       IS DISTINCT FROM\n       ( to_jsonb(OLD) - 'superseded_at' - 'updated_at' )\n    THEN\n        RAISE EXCEPTION\n            'pricing_plans rows are immutable (plan % version %): append a new '\n            'version instead of editing this one. Only superseded_at may change.',\n            OLD.plan_family_id, OLD.version;\n    END IF;\n    RETURN NEW;\nEND;\n$function$\n
registry	4	CREATE TABLE registry.sessions (id uuid DEFAULT gen_random_uuid() NOT NULL, name text NOT NULL, slug text NOT NULL, metadata jsonb, notes text, created_at timestamp with time zone DEFAULT now(), updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL, session_type text DEFAULT 'regular'::text, start_date date, end_date date, status text DEFAULT 'draft'::text, capacity integer, waitlist_enabled boolean DEFAULT true NOT NULL)
registry	5	CREATE TABLE registry.pricing_plans (id uuid DEFAULT gen_random_uuid() NOT NULL, session_id uuid, plan_scope character varying(20) DEFAULT 'customer'::character varying, plan_name text NOT NULL, plan_type text DEFAULT 'standard'::text, pricing_model_type character varying(50) DEFAULT 'fixed'::character varying, currency text DEFAULT 'USD'::text, requirements jsonb DEFAULT '{}'::jsonb, pricing_configuration jsonb DEFAULT '{}'::jsonb, metadata jsonb DEFAULT '{}'::jsonb, created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP, updated_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP, amount_cents integer DEFAULT 0 NOT NULL, plan_family_id uuid NOT NULL, version integer DEFAULT 1 NOT NULL, superseded_at timestamp with time zone)
registry	6	CREATE TABLE registry.enrollments (id uuid DEFAULT gen_random_uuid() NOT NULL, session_id uuid NOT NULL, student_id uuid NOT NULL, status text DEFAULT 'active'::text, metadata jsonb, created_at timestamp with time zone DEFAULT now(), updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL, family_member_id uuid, payment_id uuid, parent_id uuid, student_type text DEFAULT 'family_member'::text, drop_reason text, dropped_at timestamp with time zone, dropped_by uuid, refund_status text DEFAULT 'none'::text, transfer_to_session_id uuid, transfer_status text DEFAULT 'none'::text, refund_amount_cents integer)
registry	7	CREATE TABLE registry.drop_requests (id uuid DEFAULT gen_random_uuid() NOT NULL, enrollment_id uuid NOT NULL, requested_by uuid NOT NULL, reason text NOT NULL, refund_requested boolean DEFAULT false, status text DEFAULT 'pending'::text, admin_notes text, processed_by uuid, processed_at timestamp with time zone, created_at timestamp with time zone DEFAULT now(), updated_at timestamp with time zone DEFAULT now(), refund_amount_requested_cents integer)
registry	8	CREATE TABLE registry.transfer_requests (id uuid DEFAULT gen_random_uuid() NOT NULL, enrollment_id uuid NOT NULL, target_session_id uuid NOT NULL, requested_by uuid NOT NULL, reason text NOT NULL, status text DEFAULT 'pending'::text, admin_notes text, processed_by uuid, processed_at timestamp with time zone, created_at timestamp with time zone DEFAULT now(), updated_at timestamp with time zone DEFAULT now())
registry	9	CREATE TABLE registry.waitlist (id uuid DEFAULT gen_random_uuid() NOT NULL, session_id uuid NOT NULL, location_id uuid NOT NULL, student_id uuid NOT NULL, parent_id uuid NOT NULL, "position" integer NOT NULL, status text DEFAULT 'waiting'::text NOT NULL, offered_at timestamp with time zone, expires_at timestamp with time zone, notes text, created_at timestamp with time zone DEFAULT now(), updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL, family_member_id uuid)
registry	10	CREATE TABLE registry.attendance_records (id uuid DEFAULT gen_random_uuid() NOT NULL, event_id uuid NOT NULL, student_id uuid NOT NULL, status text NOT NULL, marked_at timestamp with time zone DEFAULT now() NOT NULL, marked_by uuid NOT NULL, notes text, created_at timestamp with time zone DEFAULT now(), updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL, family_member_id uuid)
registry	11	CREATE TABLE registry.payment_items (id uuid DEFAULT gen_random_uuid() NOT NULL, payment_id uuid NOT NULL, enrollment_id uuid, description text NOT NULL, quantity integer DEFAULT 1, metadata jsonb DEFAULT '{}'::jsonb, created_at timestamp with time zone DEFAULT CURRENT_TIMESTAMP, amount_cents integer DEFAULT 0 NOT NULL, pricing_plan_id uuid)
registry	12	CREATE TABLE registry.session_events (id uuid DEFAULT gen_random_uuid() NOT NULL, session_id uuid NOT NULL, event_id uuid NOT NULL, created_at timestamp with time zone DEFAULT now(), updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL)
registry	13	CREATE TABLE registry.session_teachers (id uuid DEFAULT gen_random_uuid() NOT NULL, session_id uuid NOT NULL, teacher_id uuid NOT NULL, created_at timestamp with time zone DEFAULT now(), updated_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL)
registry	14	ALTER TABLE registry.sessions ADD CONSTRAINT sessions_status_check CHECK ((status = ANY (ARRAY['draft'::text, 'published'::text, 'closed'::text])))
registry	15	ALTER TABLE registry.sessions ADD CONSTRAINT sessions_pkey PRIMARY KEY (id)
registry	16	ALTER TABLE registry.sessions ADD CONSTRAINT sessions_name_key UNIQUE (name)
registry	17	ALTER TABLE registry.sessions ADD CONSTRAINT sessions_slug_key UNIQUE (slug)
registry	18	CREATE INDEX idx_sessions_name ON registry.sessions USING btree (name)
registry	19	CREATE INDEX idx_sessions_slug ON registry.sessions USING btree (slug)
registry	20	CREATE INDEX idx_sessions_created_at ON registry.sessions USING btree (created_at)
registry	21	ALTER TABLE registry.pricing_plans ADD CONSTRAINT pricing_plans_percentage_rate_check CHECK (( pricing_configuration->>'percentage' IS NULL AND\n                      pricing_model_type NOT IN ('percentage', 'hybrid', 'revenue_share') ) OR\n                    CASE WHEN pricing_configuration->>'percentage'\n                              ~ '^[+-]?([0-9]+\\.?[0-9]*|\\.[0-9]+)([eE][+-]?[0-9]+)?$'\n                         THEN (pricing_configuration->>'percentage')::numeric BETWEEN 0 AND 1\n                          AND (pricing_configuration->>'percentage')::numeric\n                              = round( (pricing_configuration->>'percentage')::numeric, 4 )\n                         ELSE false\n                    END )
registry	22	ALTER TABLE registry.pricing_plans ADD CONSTRAINT pricing_plans_plan_scope_check CHECK (plan_scope IN ('customer', 'tenant', 'platform'))
registry	23	ALTER TABLE registry.pricing_plans ADD CONSTRAINT pricing_plans_pricing_model_type_check CHECK (pricing_model_type IN ('fixed', 'percentage', 'tiered', 'hybrid', 'transaction_fee'))
registry	24	ALTER TABLE registry.pricing_plans ADD CONSTRAINT pricing_plans_pkey PRIMARY KEY (id)
registry	25	CREATE UNIQUE INDEX pricing_plans_family_version_key ON registry.pricing_plans USING btree (plan_family_id, version)
registry	26	CREATE UNIQUE INDEX pricing_plans_one_current_per_family ON registry.pricing_plans USING btree (plan_family_id) WHERE (superseded_at IS NULL)
registry	27	ALTER TABLE registry.enrollments ADD CONSTRAINT enrollments_refund_status_check CHECK ((refund_status = ANY (ARRAY['none'::text, 'pending'::text, 'approved'::text, 'processed'::text, 'denied'::text])))
registry	28	ALTER TABLE registry.enrollments ADD CONSTRAINT enrollments_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'active'::text, 'cancelled'::text, 'waitlisted'::text])))
registry	29	ALTER TABLE registry.enrollments ADD CONSTRAINT enrollments_student_type_check CHECK ((student_type = ANY (ARRAY['family_member'::text, 'individual'::text, 'group_member'::text, 'corporate'::text])))
registry	30	ALTER TABLE registry.enrollments ADD CONSTRAINT enrollments_transfer_status_check CHECK ((transfer_status = ANY (ARRAY['none'::text, 'requested'::text, 'approved'::text, 'denied'::text, 'completed'::text])))
registry	31	ALTER TABLE registry.enrollments ADD CONSTRAINT enrollments_pkey PRIMARY KEY (id)
registry	32	CREATE INDEX idx_enrollments_family_member_id ON registry.enrollments USING btree (family_member_id)
registry	33	CREATE INDEX idx_enrollments_payment_id ON registry.enrollments USING btree (payment_id)
registry	34	CREATE INDEX idx_enrollments_session_id ON registry.enrollments USING btree (session_id)
registry	35	CREATE INDEX idx_enrollments_status ON registry.enrollments USING btree (status)
registry	36	CREATE INDEX idx_enrollments_session_status ON registry.enrollments USING btree (session_id, status)
registry	37	CREATE INDEX idx_enrollments_created_at ON registry.enrollments USING btree (created_at)
registry	38	CREATE INDEX idx_enrollments_dashboard ON registry.enrollments USING btree (status, created_at) WHERE (status = ANY (ARRAY['active'::text, 'pending'::text]))
registry	39	CREATE INDEX idx_enrollments_parent_id ON registry.enrollments USING btree (parent_id)
registry	40	CREATE INDEX idx_enrollments_student_type ON registry.enrollments USING btree (student_type)
registry	41	CREATE INDEX idx_enrollments_drop_status ON registry.enrollments USING btree (status) WHERE (drop_reason IS NOT NULL)
registry	42	CREATE UNIQUE INDEX enrollments_payment_dedup ON registry.enrollments USING btree (session_id, student_id, payment_id) WHERE (payment_id IS NOT NULL)
registry	43	CREATE UNIQUE INDEX enrollments_session_student_type_live ON registry.enrollments USING btree (session_id, student_id, student_type) WHERE (status IS DISTINCT FROM 'cancelled'::text)
registry	44	ALTER TABLE registry.drop_requests ADD CONSTRAINT drop_requests_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'approved'::text, 'denied'::text])))
registry	45	ALTER TABLE registry.drop_requests ADD CONSTRAINT drop_requests_pkey PRIMARY KEY (id)
registry	46	CREATE INDEX idx_drop_requests_enrollment_id ON registry.drop_requests USING btree (enrollment_id)
registry	47	CREATE INDEX idx_drop_requests_status ON registry.drop_requests USING btree (status)
registry	48	ALTER TABLE registry.transfer_requests ADD CONSTRAINT transfer_requests_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'approved'::text, 'denied'::text, 'completed'::text])))
registry	49	ALTER TABLE registry.transfer_requests ADD CONSTRAINT transfer_requests_pkey PRIMARY KEY (id)
registry	50	CREATE INDEX idx_transfer_requests_enrollment_id ON registry.transfer_requests USING btree (enrollment_id)
registry	51	CREATE INDEX idx_transfer_requests_status ON registry.transfer_requests USING btree (status)
registry	52	ALTER TABLE registry.waitlist ADD CONSTRAINT waitlist_status_check CHECK ((status = ANY (ARRAY['waiting'::text, 'offered'::text, 'accepted'::text, 'expired'::text, 'declined'::text])))
registry	53	ALTER TABLE registry.waitlist ADD CONSTRAINT waitlist_pkey PRIMARY KEY (id)
registry	54	ALTER TABLE registry.waitlist ADD CONSTRAINT waitlist_session_id_student_id_key UNIQUE (session_id, student_id)
registry	55	CREATE INDEX idx_waitlist_session_id ON registry.waitlist USING btree (session_id)
registry	56	CREATE INDEX idx_waitlist_student_id ON registry.waitlist USING btree (student_id)
registry	57	CREATE INDEX idx_waitlist_parent_id ON registry.waitlist USING btree (parent_id)
registry	58	CREATE INDEX idx_waitlist_status ON registry.waitlist USING btree (status)
registry	59	CREATE INDEX idx_waitlist_position ON registry.waitlist USING btree (session_id, "position")
registry	60	CREATE INDEX idx_waitlist_family_member_id ON registry.waitlist USING btree (family_member_id)
registry	61	CREATE INDEX idx_waitlist_expires_at ON registry.waitlist USING btree (expires_at) WHERE (expires_at IS NOT NULL)
registry	62	CREATE INDEX idx_waitlist_active ON registry.waitlist USING btree (session_id, "position") WHERE (status = ANY (ARRAY['waiting'::text, 'offered'::text]))
registry	63	ALTER TABLE registry.attendance_records ADD CONSTRAINT attendance_records_status_check CHECK ((status = ANY (ARRAY['present'::text, 'absent'::text])))
registry	64	ALTER TABLE registry.attendance_records ADD CONSTRAINT attendance_records_pkey PRIMARY KEY (id)
registry	65	ALTER TABLE registry.attendance_records ADD CONSTRAINT attendance_records_event_id_student_id_key UNIQUE (event_id, student_id)
registry	66	CREATE INDEX idx_attendance_event_id ON registry.attendance_records USING btree (event_id)
registry	67	CREATE INDEX idx_attendance_student_id ON registry.attendance_records USING btree (student_id)
registry	68	CREATE INDEX idx_attendance_marked_at ON registry.attendance_records USING btree (marked_at)
registry	69	CREATE INDEX idx_attendance_status ON registry.attendance_records USING btree (status)
registry	70	CREATE INDEX idx_attendance_family_member_id ON registry.attendance_records USING btree (family_member_id)
registry	71	CREATE INDEX idx_attendance_event_student ON registry.attendance_records USING btree (event_id, student_id)
registry	72	ALTER TABLE registry.payment_items ADD CONSTRAINT payment_items_pkey PRIMARY KEY (id)
registry	73	CREATE INDEX idx_payment_items_payment_id ON registry.payment_items USING btree (payment_id)
registry	74	CREATE INDEX payment_items_pricing_plan_id_idx ON registry.payment_items USING btree (pricing_plan_id) WHERE (pricing_plan_id IS NOT NULL)
registry	75	ALTER TABLE registry.session_events ADD CONSTRAINT session_events_pkey PRIMARY KEY (id)
registry	76	ALTER TABLE registry.session_events ADD CONSTRAINT session_events_session_id_event_id_key UNIQUE (session_id, event_id)
registry	77	ALTER TABLE registry.session_teachers ADD CONSTRAINT session_teachers_pkey PRIMARY KEY (id)
registry	78	ALTER TABLE registry.session_teachers ADD CONSTRAINT session_teachers_session_id_teacher_id_key UNIQUE (session_id, teacher_id)
registry	79	CREATE INDEX idx_session_teachers_session_id ON registry.session_teachers USING btree (session_id)
registry	80	CREATE INDEX idx_session_teachers_teacher_id ON registry.session_teachers USING btree (teacher_id)
registry	81	CREATE INDEX idx_session_teachers_created_at ON registry.session_teachers USING btree (created_at)
registry	82	ALTER TABLE registry.enrollments ADD CONSTRAINT enrollments_dropped_by_fkey FOREIGN KEY (dropped_by) REFERENCES registry.users(id)
registry	83	ALTER TABLE registry.enrollments ADD CONSTRAINT enrollments_family_member_id_fkey FOREIGN KEY (family_member_id) REFERENCES registry.family_members(id)
registry	84	ALTER TABLE registry.enrollments ADD CONSTRAINT enrollments_parent_id_fkey FOREIGN KEY (parent_id) REFERENCES registry.users(id)
registry	85	ALTER TABLE registry.enrollments ADD CONSTRAINT enrollments_payment_id_fkey FOREIGN KEY (payment_id) REFERENCES registry.payments(id)
registry	86	ALTER TABLE registry.enrollments ADD CONSTRAINT enrollments_session_id_fkey FOREIGN KEY (session_id) REFERENCES registry.sessions(id)
registry	87	ALTER TABLE registry.enrollments ADD CONSTRAINT enrollments_transfer_to_session_id_fkey FOREIGN KEY (transfer_to_session_id) REFERENCES registry.sessions(id)
registry	88	ALTER TABLE registry.drop_requests ADD CONSTRAINT drop_requests_enrollment_id_fkey FOREIGN KEY (enrollment_id) REFERENCES registry.enrollments(id)
registry	89	ALTER TABLE registry.drop_requests ADD CONSTRAINT drop_requests_processed_by_fkey FOREIGN KEY (processed_by) REFERENCES registry.users(id)
registry	90	ALTER TABLE registry.drop_requests ADD CONSTRAINT drop_requests_requested_by_fkey FOREIGN KEY (requested_by) REFERENCES registry.users(id)
registry	91	ALTER TABLE registry.transfer_requests ADD CONSTRAINT transfer_requests_enrollment_id_fkey FOREIGN KEY (enrollment_id) REFERENCES registry.enrollments(id)
registry	92	ALTER TABLE registry.transfer_requests ADD CONSTRAINT transfer_requests_processed_by_fkey FOREIGN KEY (processed_by) REFERENCES registry.users(id)
registry	93	ALTER TABLE registry.transfer_requests ADD CONSTRAINT transfer_requests_requested_by_fkey FOREIGN KEY (requested_by) REFERENCES registry.users(id)
registry	94	ALTER TABLE registry.transfer_requests ADD CONSTRAINT transfer_requests_target_session_id_fkey FOREIGN KEY (target_session_id) REFERENCES registry.sessions(id)
registry	95	ALTER TABLE registry.waitlist ADD CONSTRAINT waitlist_family_member_id_fkey FOREIGN KEY (family_member_id) REFERENCES registry.family_members(id)
registry	96	ALTER TABLE registry.waitlist ADD CONSTRAINT waitlist_location_id_fkey FOREIGN KEY (location_id) REFERENCES registry.locations(id)
registry	97	ALTER TABLE registry.waitlist ADD CONSTRAINT waitlist_parent_id_fkey FOREIGN KEY (parent_id) REFERENCES registry.users(id)
registry	98	ALTER TABLE registry.waitlist ADD CONSTRAINT waitlist_session_id_fkey FOREIGN KEY (session_id) REFERENCES registry.sessions(id)
registry	99	ALTER TABLE registry.attendance_records ADD CONSTRAINT attendance_records_event_id_fkey FOREIGN KEY (event_id) REFERENCES registry.events(id)
registry	100	ALTER TABLE registry.attendance_records ADD CONSTRAINT attendance_records_family_member_id_fkey FOREIGN KEY (family_member_id) REFERENCES registry.family_members(id)
registry	101	ALTER TABLE registry.attendance_records ADD CONSTRAINT attendance_records_marked_by_fkey FOREIGN KEY (marked_by) REFERENCES registry.users(id)
registry	102	ALTER TABLE registry.payment_items ADD CONSTRAINT payment_items_payment_id_fkey FOREIGN KEY (payment_id) REFERENCES registry.payments(id) ON DELETE CASCADE
registry	103	ALTER TABLE registry.session_events ADD CONSTRAINT session_events_event_id_fkey FOREIGN KEY (event_id) REFERENCES registry.events(id)
registry	104	ALTER TABLE registry.session_events ADD CONSTRAINT session_events_session_id_fkey FOREIGN KEY (session_id) REFERENCES registry.sessions(id)
registry	105	ALTER TABLE registry.session_teachers ADD CONSTRAINT session_teachers_session_id_fkey FOREIGN KEY (session_id) REFERENCES registry.sessions(id)
registry	106	ALTER TABLE registry.session_teachers ADD CONSTRAINT session_teachers_teacher_id_fkey FOREIGN KEY (teacher_id) REFERENCES registry.users(id)
registry	107	CREATE TRIGGER pricing_plans_family_default BEFORE INSERT ON registry.pricing_plans FOR EACH ROW EXECUTE FUNCTION registry.pricing_plan_family_default()
registry	108	CREATE TRIGGER pricing_plans_terms_immutable BEFORE UPDATE ON registry.pricing_plans FOR EACH ROW EXECUTE FUNCTION registry.pricing_plan_terms_immutable()
registry	109	COMMENT ON TABLE registry.pricing_plans IS 'Defines pricing plans (what is offered) - relationship-agnostic.\nWHO gets access is handled by pricing_relationships table.\nPlans can have different scopes: customer (B2C), tenant (B2B), or platform (infrastructure).'
registry	110	COMMENT ON COLUMN registry.enrollments.payment_id IS 'Reference to payment record for this enrollment'
registry	111	COMMENT ON COLUMN registry.enrollments.drop_reason IS 'Reason why enrollment was dropped'
registry	112	COMMENT ON COLUMN registry.enrollments.dropped_at IS 'Timestamp when enrollment was dropped'
registry	113	COMMENT ON COLUMN registry.enrollments.dropped_by IS 'User who processed the drop (admin or parent)'
registry	114	COMMENT ON COLUMN registry.enrollments.refund_status IS 'Status of refund processing for dropped enrollment'
registry	115	COMMENT ON COLUMN registry.enrollments.transfer_to_session_id IS 'Target session if enrollment was transferred'
registry	116	COMMENT ON COLUMN registry.enrollments.transfer_status IS 'Status of transfer processing'
registry	117	COMMENT ON COLUMN registry.enrollments.refund_amount_cents IS 'Amount refunded for dropped enrollment, in cents'
registry	118	COMMENT ON TABLE registry.drop_requests IS 'Requests to drop enrollments that require admin approval'
registry	119	COMMENT ON TABLE registry.transfer_requests IS 'Requests to transfer enrollments between sessions'
registry	120	CREATE TRIGGER update_waitlist_updated_at BEFORE UPDATE ON registry.waitlist FOR EACH ROW EXECUTE FUNCTION registry.update_updated_at_column()
registry	121	CREATE TRIGGER update_attendance_records_updated_at BEFORE UPDATE ON registry.attendance_records FOR EACH ROW EXECUTE FUNCTION registry.update_updated_at_column()
\.


--
-- Data for Name: removed_free_platform_plan; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.removed_free_platform_plan (id, session_id, plan_scope, plan_name, plan_type, pricing_model_type, currency, requirements, pricing_configuration, metadata, created_at, updated_at, amount_cents, plan_family_id, version, superseded_at) FROM stdin;
c1a4d043-810d-4e46-a5d0-940465b80989	\N	platform	Registry Free	standard	percentage	USD	{}	{"applies_to": "customer_payments", "percentage": 0.00, "minimum_monthly": 0, "refund_application_fee": true}	{"default": true, "description": "Platform fallback: no revenue share"}	2026-12-31 15:12:04.519124+00	2026-12-31 15:12:04.519124+00	0	c1a4d043-810d-4e46-a5d0-940465b80989	1	\N
\.


--
-- Data for Name: retired_platform_plans; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.retired_platform_plans (id, session_id, plan_scope, plan_name, plan_type, pricing_model_type, currency, requirements, pricing_configuration, metadata, created_at, updated_at, amount_cents, plan_family_id, version, superseded_at) FROM stdin;
e2edb2c7-6ad1-4825-b22b-599db1ce3329	\N	tenant	Registry Standard - $200/month	subscription	fixed	USD	{}	{"includes": ["unlimited_programs", "unlimited_enrollments", "email_support"], "monthly_amount": 200.00}	{"default": true, "description": "Standard monthly subscription"}	2026-12-31 15:12:03.795881+00	2026-12-31 15:12:03.795881+00	20000	e2edb2c7-6ad1-4825-b22b-599db1ce3329	1	\N
0ccb8275-fc9f-4d6e-b3cf-b61f9a54aded	\N	tenant	Registry Plus - $100/month + 1%	hybrid	hybrid	USD	{}	{"applies_to": "customer_payments", "percentage": 0.01, "monthly_base": 100.00}	{"default": false, "description": "Reduced monthly fee with revenue share"}	2026-12-31 15:12:03.795881+00	2026-12-31 15:12:03.795881+00	10000	0ccb8275-fc9f-4d6e-b3cf-b61f9a54aded	1	\N
d726689c-dfb1-4da9-8da6-aa9140e54db2	\N	tenant	Studio	standard	hybrid	USD	{}	{"applies_to": "customer_payments", "percentage": 0.02, "description": "Everything in Solo, plus multi-location scheduling", "refund_application_fee": true}	{"coming_soon": true, "description": "Everything in Solo, plus multi-location scheduling", "seeded_tier": "Studio", "display_order": 2, "created_by_migration": "seed-tier-pricing-options"}	2026-12-31 15:12:05.063078+00	2026-12-31 15:12:05.063078+00	19900	d726689c-dfb1-4da9-8da6-aa9140e54db2	1	\N
6a3fd356-a498-46e4-b2b0-d6dbce7baddf	\N	tenant	Empire	standard	hybrid	USD	{}	{"applies_to": "customer_payments", "percentage": 0.01, "description": "Everything in Studio, plus priority support", "refund_application_fee": true}	{"coming_soon": true, "description": "Everything in Studio, plus priority support", "seeded_tier": "Empire", "display_order": 3, "created_by_migration": "seed-tier-pricing-options"}	2026-12-31 15:12:05.063078+00	2026-12-31 15:12:05.063078+00	99900	6a3fd356-a498-46e4-b2b0-d6dbce7baddf	1	\N
\.


--
-- Data for Name: api_keys; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.api_keys (id, user_id, key_hash, key_prefix, name, scopes, expires_at, last_used_at, created_at) FROM stdin;
\.


--
-- Data for Name: entitlement_past_due_invoices; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.entitlement_past_due_invoices (entitlement_id, invoice_id, failed_at) FROM stdin;
\.


--
-- Data for Name: entitlement_refunds; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.entitlement_refunds (id, entitlement_id, amount_cents, stripe_refund_id, recorded_at, payment_id) FROM stdin;
\.


--
-- Data for Name: entitlement_requests; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.entitlement_requests (id, entitlement_id, kind, workflow_run_id, outcome, state, requested_by, decided_by, decided_at, note, created_at) FROM stdin;
\.


--
-- Data for Name: entitlement_units; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.entitlement_units (entitlement_id, resource_id, unit) FROM stdin;
\.


--
-- Data for Name: entitlement_uses; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.entitlement_uses (entitlement_id, occurrence_id, recorded_by, recorded_at, event_id, mark, credit_entitlement_id) FROM stdin;
\.


--
-- Data for Name: entitlements; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.entitlements (id, holder_user_id, holder_family_member_id, holder_tenant_id, payer_user_id, offer_version_id, payment_plan_id, in_effect, created_at, offer_id, plan_kind, state, ended_at, ended_reason, payment_id, payment_share_cents, terms_version, past_due_since, transferred_from_entitlement_id, stripe_subscription_id, stripe_subscription_ended_at) FROM stdin;
00000000-0000-0000-0004-000000000002	\N	\N	00000000-0000-0000-0000-000000000000	\N	00000000-0000-0000-0003-000000000002	revenue_share	["2026-12-31 15:12:06.408383+00",)	2026-12-31 15:12:06.408383+00	00000000-0000-0000-0002-000000000002	percentage_of_sales	active	\N	\N	\N	\N	\N	\N	\N	\N	\N
00000000-0000-0000-0004-000000000003	\N	\N	00000000-0000-0000-0000-000000000000	\N	00000000-0000-0000-0003-000000000003	one_time	["2026-12-31 15:12:06.408383+00",)	2026-12-31 15:12:06.408383+00	00000000-0000-0000-0002-000000000003	one_time	active	\N	\N	\N	\N	\N	\N	\N	\N	\N
00000000-0000-0000-0004-000000000011	\N	\N	00000000-0000-0000-0000-000000000000	\N	00000000-0000-0000-0003-000000000011	one_time	["2026-12-31 15:12:06.408383+00",)	2026-12-31 15:12:06.408383+00	00000000-0000-0000-0002-000000000011	one_time	active	\N	\N	\N	\N	\N	\N	\N	\N	\N
00000000-0000-0000-0004-000000000012	\N	\N	00000000-0000-0000-0000-000000000000	\N	00000000-0000-0000-0003-000000000012	one_time	["2026-12-31 15:12:06.408383+00",)	2026-12-31 15:12:06.408383+00	00000000-0000-0000-0002-000000000012	one_time	active	\N	\N	\N	\N	\N	\N	\N	\N	\N
00000000-0000-0000-0004-000000000013	\N	\N	00000000-0000-0000-0000-000000000000	\N	00000000-0000-0000-0003-000000000013	one_time	["2026-12-31 15:12:06.408383+00",)	2026-12-31 15:12:06.408383+00	00000000-0000-0000-0002-000000000013	one_time	active	\N	\N	\N	\N	\N	\N	\N	\N	\N
00000000-0000-0000-0004-000000000014	\N	\N	00000000-0000-0000-0000-000000000000	\N	00000000-0000-0000-0003-000000000014	one_time	["2026-12-31 15:12:06.408383+00",)	2026-12-31 15:12:06.408383+00	00000000-0000-0000-0002-000000000014	one_time	active	\N	\N	\N	\N	\N	\N	\N	\N	\N
00000000-0000-0000-0004-000000000015	\N	\N	00000000-0000-0000-0000-000000000000	\N	00000000-0000-0000-0003-000000000015	one_time	["2026-12-31 15:12:06.408383+00",)	2026-12-31 15:12:06.408383+00	00000000-0000-0000-0002-000000000015	one_time	active	\N	\N	\N	\N	\N	\N	\N	\N	\N
00000000-0000-0001-0004-000000000001	\N	\N	00000000-0000-0000-0000-000000000000	\N	00000000-0000-0001-0003-000000000001	one_time	["2026-12-31 15:12:06.497433+00",)	2026-12-31 15:12:06.497433+00	00000000-0000-0001-0002-000000000001	one_time	active	\N	\N	\N	\N	\N	\N	\N	\N	\N
92fe8305-f0ff-908e-a83f-54f96bd1f865	\N	\N	00000000-0000-0000-0000-000000000000	\N	b0f65e0b-d494-efe3-bc10-e5c45b7c386f	one_time	["2026-12-31 15:12:08.454807+00",)	2026-12-31 15:12:08.454807+00	678c9d56-aac7-01e1-b799-1e68de24830f	one_time	active	\N	\N	\N	\N	\N	\N	\N	\N	\N
\.


--
-- Data for Name: events; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.events (id, "time", duration, location_id, project_id, teacher_id, metadata, notes, created_at, updated_at, min_age, max_age, capacity, event_type, status, session_resource_id) FROM stdin;
\.


--
-- Data for Name: family_members; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.family_members (id, family_id, child_name, birth_date, grade, medical_info, emergency_contact, notes, created_at, updated_at) FROM stdin;
\.


--
-- Data for Name: holds; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.holds (id, resource_id, units, workflow_run_id, expires_at, state, placed_at, lifetime) FROM stdin;
\.


--
-- Data for Name: locations; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.locations (id, name, slug, address_info, metadata, notes, created_at, updated_at, address_street, address_city, address_state, address_zip, capacity, contact_info, facilities, latitude, longitude, contact_person_id, time_zone) FROM stdin;
aa0c0531-ec7a-4f2a-9dfe-60c634128398	Online	online	{"type": "virtual"}	\N	\N	2026-12-31 15:12:04.135245+00	2026-12-31 15:12:04.135245	\N	\N	\N	\N	\N	\N	\N	\N	\N	\N	America/New_York
\.


--
-- Data for Name: magic_link_tokens; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.magic_link_tokens (id, user_id, token_hash, purpose, expires_at, consumed_at, created_at, verified_at, code_tries) FROM stdin;
\.


--
-- Data for Name: message_recipients; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.message_recipients (id, message_id, recipient_id, recipient_type, delivered_at, read_at, created_at) FROM stdin;
\.


--
-- Data for Name: message_templates; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.message_templates (id, name, subject_template, body_template, message_type, scope, variables, created_by, is_active, created_at, updated_at) FROM stdin;
72deef31-c073-4a0e-a0f0-af025f44b0f6	Program Announcement	Important Update: {{program_name}}	Dear {{parent_name}},\n\nWe have an important announcement regarding {{program_name}}.\n\n{{announcement_details}}\n\nIf you have any questions, please don't hesitate to contact us.\n\nBest regards,\n{{sender_name}}\n{{organization_name}}	announcement	program	{"parent_name": "Parent's name", "sender_name": "Staff member name", "program_name": "Name of the program", "organization_name": "Organization name", "announcement_details": "Details of the announcement"}	00000000-0000-0000-0000-000000000000	t	2026-12-31 15:12:03.328024+00	2026-12-31 15:12:03.328024+00
d766f5a2-6c29-45d1-8fa2-216a28780e3a	Session Update	Session Update: {{session_name}}	Dear {{parent_name}},\n\nWe wanted to update you about {{session_name}} for {{child_name}}.\n\n{{update_details}}\n\nThank you for your understanding.\n\nBest regards,\n{{sender_name}}	update	session	{"child_name": "Child's name", "parent_name": "Parent's name", "sender_name": "Staff member name", "session_name": "Name of the session", "update_details": "Details of the update"}	00000000-0000-0000-0000-000000000000	t	2026-12-31 15:12:03.328024+00	2026-12-31 15:12:03.328024+00
9fc7bad5-a1af-4218-a6b2-50934b73764b	Emergency Alert	URGENT: {{emergency_title}}	Dear {{parent_name}},\n\nThis is an urgent message regarding {{scope_description}}.\n\n{{emergency_details}}\n\nPlease take immediate action as needed.\n\n{{contact_information}}\n\n{{sender_name}}\n{{organization_name}}	emergency	tenant-wide	{"parent_name": "Parent's name", "sender_name": "Staff member name", "emergency_title": "Title of emergency", "emergency_details": "Emergency details", "organization_name": "Organization name", "scope_description": "What the emergency affects", "contact_information": "Emergency contact info"}	00000000-0000-0000-0000-000000000000	t	2026-12-31 15:12:03.328024+00	2026-12-31 15:12:03.328024+00
\.


--
-- Data for Name: messages; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.messages (id, sender_id, subject, body, message_type, scope, scope_id, scheduled_for, sent_at, created_at, updated_at, cancelled_at) FROM stdin;
\.


--
-- Data for Name: metering_events; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.metering_events (id, entitlement_id, holder_tenant_id, resource_id, reason, meter_key, quantity, labels, occurred_at, source_kind, source_id, backfilled, stripe_reported_at, stripe_report_error, stripe_first_attempt_at, stripe_ambiguous, stripe_alerted_at, created_at) FROM stdin;
\.


--
-- Data for Name: notifications; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.notifications (id, user_id, type, channel, subject, message, metadata, sent_at, read_at, failed_at, failure_reason, created_at, updated_at, to_email, to_name) FROM stdin;
\.


--
-- Data for Name: oauth_authorization_codes; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.oauth_authorization_codes (id, code_hash, client_id, user_id, tenant_id, redirect_uri, code_challenge, scopes, resource, expires_at, consumed_at, created_at) FROM stdin;
\.


--
-- Data for Name: oauth_clients; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.oauth_clients (id, client_name, redirect_uris, created_at) FROM stdin;
\.


--
-- Data for Name: oauth_tokens; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.oauth_tokens (id, token_hash, kind, grant_id, client_id, user_id, tenant_id, scopes, resource, expires_at, rotated_at, revoked_at, last_used_at, created_at) FROM stdin;
\.


--
-- Data for Name: offer_version_meters; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.offer_version_meters (offer_version_id, meter_key, labels, unit_price_cents, currency, stripe_meter_id, stripe_price_id) FROM stdin;
e829ba5a-ee44-bc47-c011-05bef0431ecc	email_sends	{}	0	usd	\N	\N
e829ba5a-ee44-bc47-c011-05bef0431ecc	workflow_runs	{}	0	usd	\N	\N
6161e83c-370a-4bd2-94b5-40a1848675a6	email_sends	{}	0	usd	\N	\N
6161e83c-370a-4bd2-94b5-40a1848675a6	workflow_runs	{}	0	usd	\N	\N
7dbfacf0-d3be-cb73-51bb-1dc29d248909	email_sends	{}	0	usd	\N	\N
7dbfacf0-d3be-cb73-51bb-1dc29d248909	workflow_runs	{}	0	usd	\N	\N
777037ab-4fbc-1469-6a81-1a1d38f7f07e	email_sends	{}	0	usd	\N	\N
777037ab-4fbc-1469-6a81-1a1d38f7f07e	workflow_runs	{}	0	usd	\N	\N
\.


--
-- Data for Name: offer_version_payment_plans; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.offer_version_payment_plans (offer_version_id, id, kind, fraction, count, cadence, surcharge_pct) FROM stdin;
00000000-0000-0000-0003-000000000001	revenue_share	percentage_of_sales	0.025	\N	\N	\N
00000000-0000-0000-0003-000000000002	revenue_share	percentage_of_sales	0	\N	\N	\N
00000000-0000-0000-0003-000000000003	one_time	one_time	\N	\N	\N	\N
00000000-0000-0000-0003-000000000011	one_time	one_time	\N	\N	\N	\N
00000000-0000-0000-0003-000000000012	one_time	one_time	\N	\N	\N	\N
00000000-0000-0000-0003-000000000013	one_time	one_time	\N	\N	\N	\N
00000000-0000-0000-0003-000000000014	one_time	one_time	\N	\N	\N	\N
00000000-0000-0000-0003-000000000015	one_time	one_time	\N	\N	\N	\N
00000000-0000-0001-0003-000000000001	one_time	one_time	\N	\N	\N	\N
9bc4069a-f0a7-0026-3a84-aeb0d0732995	revenue_share	percentage_of_sales	0.025	\N	\N	\N
2f570c64-dad4-c0aa-5848-3219eb752c76	revenue_share	percentage_of_sales	0.025	\N	\N	\N
8f6581c5-d82a-4bc8-146f-5366c29e6a86	revenue_share	percentage_of_sales	0.025	\N	\N	\N
b0f65e0b-d494-efe3-bc10-e5c45b7c386f	one_time	one_time	\N	\N	\N	\N
e829ba5a-ee44-bc47-c011-05bef0431ecc	revenue_share	percentage_of_sales	0.025	\N	\N	\N
6161e83c-370a-4bd2-94b5-40a1848675a6	revenue_share	percentage_of_sales	0.025	\N	\N	\N
7dbfacf0-d3be-cb73-51bb-1dc29d248909	revenue_share	percentage_of_sales	0.025	\N	\N	\N
777037ab-4fbc-1469-6a81-1a1d38f7f07e	revenue_share	percentage_of_sales	0.025	\N	\N	\N
\.


--
-- Data for Name: offer_version_resources; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.offer_version_resources (offer_version_id, resource_id) FROM stdin;
9bc4069a-f0a7-0026-3a84-aeb0d0732995	806aca8f-6b02-ee48-0d63-36a58fdb8bc9
9bc4069a-f0a7-0026-3a84-aeb0d0732995	d7a0cd48-f5a3-dbf7-759f-782c2feaacb6
9bc4069a-f0a7-0026-3a84-aeb0d0732995	b0175cb8-3c98-5941-e463-e388919d0762
9bc4069a-f0a7-0026-3a84-aeb0d0732995	be067612-3b3f-14d7-cc9d-e7dcbac4cb2e
9bc4069a-f0a7-0026-3a84-aeb0d0732995	0f476970-32f9-eb3a-2090-0edcc01caffc
9bc4069a-f0a7-0026-3a84-aeb0d0732995	a8b7fe9b-1e51-849b-0070-b2026176a71a
9bc4069a-f0a7-0026-3a84-aeb0d0732995	00000000-0000-0000-0001-000000000011
9bc4069a-f0a7-0026-3a84-aeb0d0732995	00000000-0000-0000-0001-000000000001
9bc4069a-f0a7-0026-3a84-aeb0d0732995	00000000-0000-0000-0001-000000000014
9bc4069a-f0a7-0026-3a84-aeb0d0732995	be868677-0995-799c-094e-4b1d4dd5fea1
9bc4069a-f0a7-0026-3a84-aeb0d0732995	38071009-96e5-8856-8ab3-eeb4cf635be7
9bc4069a-f0a7-0026-3a84-aeb0d0732995	2be7da75-3682-2150-dad2-3af3ee9af1a9
9bc4069a-f0a7-0026-3a84-aeb0d0732995	4a979b2a-69a0-f824-24da-bf5418e68500
9bc4069a-f0a7-0026-3a84-aeb0d0732995	e82ebe9f-55ad-07c4-44eb-dd3e83cfa927
9bc4069a-f0a7-0026-3a84-aeb0d0732995	aa19b1c2-e0e5-b34b-e144-6473f5ad329d
9bc4069a-f0a7-0026-3a84-aeb0d0732995	a2863997-bdb7-2109-80ba-d8697efe6e70
9bc4069a-f0a7-0026-3a84-aeb0d0732995	00a7a9e5-2593-0014-6e29-0b6849a43938
9bc4069a-f0a7-0026-3a84-aeb0d0732995	1083d29d-c553-4cf2-e13d-3f6fc38efa97
9bc4069a-f0a7-0026-3a84-aeb0d0732995	00000000-0000-0000-0001-000000000013
9bc4069a-f0a7-0026-3a84-aeb0d0732995	7b1bbb1c-53c6-4a52-6575-8b2d0d57ff35
9bc4069a-f0a7-0026-3a84-aeb0d0732995	82d0b0e8-f9ce-0f04-965e-b5393f486ed8
9bc4069a-f0a7-0026-3a84-aeb0d0732995	e70d6b60-cae6-744e-64bb-c59c5c13906b
9bc4069a-f0a7-0026-3a84-aeb0d0732995	8254f7d0-1ea9-a719-9d7b-e7663aa11ba3
9bc4069a-f0a7-0026-3a84-aeb0d0732995	00000000-0000-0000-0001-000000000015
9bc4069a-f0a7-0026-3a84-aeb0d0732995	64a006c9-0410-de32-4ae3-14173289c70a
9bc4069a-f0a7-0026-3a84-aeb0d0732995	aea73b00-e88b-815b-8f77-6f09358cfab5
9bc4069a-f0a7-0026-3a84-aeb0d0732995	bb843707-353b-aa7e-6dd0-2942e52d95b1
9bc4069a-f0a7-0026-3a84-aeb0d0732995	38f8503d-9732-ae5a-c9aa-c9e30e7b9f56
9bc4069a-f0a7-0026-3a84-aeb0d0732995	c28d80f3-76e7-2060-e76c-bebb49cfad05
9bc4069a-f0a7-0026-3a84-aeb0d0732995	9c85a744-3145-a00a-019c-5cc44f768c89
9bc4069a-f0a7-0026-3a84-aeb0d0732995	d6a30e56-511f-f3b1-bcd5-b333ab8960da
9bc4069a-f0a7-0026-3a84-aeb0d0732995	0729a219-c037-d5d5-3f4f-af65d808593b
9bc4069a-f0a7-0026-3a84-aeb0d0732995	15b95d96-27e7-1834-7f0b-9700d79b439a
9bc4069a-f0a7-0026-3a84-aeb0d0732995	e6a08b86-ff05-b3ee-0094-f303ee2e1dcb
9bc4069a-f0a7-0026-3a84-aeb0d0732995	00000000-0000-0000-0001-000000000012
9bc4069a-f0a7-0026-3a84-aeb0d0732995	d05e6a7f-e875-07c4-bae6-660adfd00086
2f570c64-dad4-c0aa-5848-3219eb752c76	4943eff0-1c62-8438-0213-84d9c9e0c10f
2f570c64-dad4-c0aa-5848-3219eb752c76	38f8503d-9732-ae5a-c9aa-c9e30e7b9f56
2f570c64-dad4-c0aa-5848-3219eb752c76	0729a219-c037-d5d5-3f4f-af65d808593b
2f570c64-dad4-c0aa-5848-3219eb752c76	b0175cb8-3c98-5941-e463-e388919d0762
2f570c64-dad4-c0aa-5848-3219eb752c76	15b95d96-27e7-1834-7f0b-9700d79b439a
2f570c64-dad4-c0aa-5848-3219eb752c76	8254f7d0-1ea9-a719-9d7b-e7663aa11ba3
2f570c64-dad4-c0aa-5848-3219eb752c76	1083d29d-c553-4cf2-e13d-3f6fc38efa97
2f570c64-dad4-c0aa-5848-3219eb752c76	aa19b1c2-e0e5-b34b-e144-6473f5ad329d
2f570c64-dad4-c0aa-5848-3219eb752c76	2be7da75-3682-2150-dad2-3af3ee9af1a9
2f570c64-dad4-c0aa-5848-3219eb752c76	c28d80f3-76e7-2060-e76c-bebb49cfad05
2f570c64-dad4-c0aa-5848-3219eb752c76	d7a0cd48-f5a3-dbf7-759f-782c2feaacb6
2f570c64-dad4-c0aa-5848-3219eb752c76	d05e6a7f-e875-07c4-bae6-660adfd00086
2f570c64-dad4-c0aa-5848-3219eb752c76	a8b7fe9b-1e51-849b-0070-b2026176a71a
2f570c64-dad4-c0aa-5848-3219eb752c76	bb843707-353b-aa7e-6dd0-2942e52d95b1
2f570c64-dad4-c0aa-5848-3219eb752c76	00000000-0000-0000-0001-000000000015
2f570c64-dad4-c0aa-5848-3219eb752c76	4a979b2a-69a0-f824-24da-bf5418e68500
2f570c64-dad4-c0aa-5848-3219eb752c76	82d0b0e8-f9ce-0f04-965e-b5393f486ed8
2f570c64-dad4-c0aa-5848-3219eb752c76	00000000-0000-0000-0001-000000000012
2f570c64-dad4-c0aa-5848-3219eb752c76	e6a08b86-ff05-b3ee-0094-f303ee2e1dcb
2f570c64-dad4-c0aa-5848-3219eb752c76	00000000-0000-0000-0001-000000000001
2f570c64-dad4-c0aa-5848-3219eb752c76	7b1bbb1c-53c6-4a52-6575-8b2d0d57ff35
2f570c64-dad4-c0aa-5848-3219eb752c76	00000000-0000-0000-0001-000000000011
2f570c64-dad4-c0aa-5848-3219eb752c76	64a006c9-0410-de32-4ae3-14173289c70a
2f570c64-dad4-c0aa-5848-3219eb752c76	e82ebe9f-55ad-07c4-44eb-dd3e83cfa927
2f570c64-dad4-c0aa-5848-3219eb752c76	be067612-3b3f-14d7-cc9d-e7dcbac4cb2e
2f570c64-dad4-c0aa-5848-3219eb752c76	806aca8f-6b02-ee48-0d63-36a58fdb8bc9
2f570c64-dad4-c0aa-5848-3219eb752c76	00a7a9e5-2593-0014-6e29-0b6849a43938
2f570c64-dad4-c0aa-5848-3219eb752c76	00000000-0000-0000-0001-000000000014
2f570c64-dad4-c0aa-5848-3219eb752c76	5e964138-9b49-21b9-b091-7bd3b125d800
2f570c64-dad4-c0aa-5848-3219eb752c76	be868677-0995-799c-094e-4b1d4dd5fea1
2f570c64-dad4-c0aa-5848-3219eb752c76	00000000-0000-0000-0001-000000000013
2f570c64-dad4-c0aa-5848-3219eb752c76	5d55704d-f899-3d82-cc6d-964127f09300
2f570c64-dad4-c0aa-5848-3219eb752c76	d6a30e56-511f-f3b1-bcd5-b333ab8960da
2f570c64-dad4-c0aa-5848-3219eb752c76	38071009-96e5-8856-8ab3-eeb4cf635be7
2f570c64-dad4-c0aa-5848-3219eb752c76	e70d6b60-cae6-744e-64bb-c59c5c13906b
2f570c64-dad4-c0aa-5848-3219eb752c76	aea73b00-e88b-815b-8f77-6f09358cfab5
2f570c64-dad4-c0aa-5848-3219eb752c76	a2863997-bdb7-2109-80ba-d8697efe6e70
2f570c64-dad4-c0aa-5848-3219eb752c76	0f476970-32f9-eb3a-2090-0edcc01caffc
2f570c64-dad4-c0aa-5848-3219eb752c76	9a8ddaf2-9fbc-ccbb-8409-173da519a7e5
2f570c64-dad4-c0aa-5848-3219eb752c76	9c85a744-3145-a00a-019c-5cc44f768c89
8f6581c5-d82a-4bc8-146f-5366c29e6a86	4943eff0-1c62-8438-0213-84d9c9e0c10f
8f6581c5-d82a-4bc8-146f-5366c29e6a86	0729a219-c037-d5d5-3f4f-af65d808593b
8f6581c5-d82a-4bc8-146f-5366c29e6a86	b0175cb8-3c98-5941-e463-e388919d0762
8f6581c5-d82a-4bc8-146f-5366c29e6a86	15b95d96-27e7-1834-7f0b-9700d79b439a
8f6581c5-d82a-4bc8-146f-5366c29e6a86	8254f7d0-1ea9-a719-9d7b-e7663aa11ba3
8f6581c5-d82a-4bc8-146f-5366c29e6a86	1083d29d-c553-4cf2-e13d-3f6fc38efa97
8f6581c5-d82a-4bc8-146f-5366c29e6a86	aa19b1c2-e0e5-b34b-e144-6473f5ad329d
8f6581c5-d82a-4bc8-146f-5366c29e6a86	2be7da75-3682-2150-dad2-3af3ee9af1a9
8f6581c5-d82a-4bc8-146f-5366c29e6a86	c28d80f3-76e7-2060-e76c-bebb49cfad05
8f6581c5-d82a-4bc8-146f-5366c29e6a86	a8b7fe9b-1e51-849b-0070-b2026176a71a
8f6581c5-d82a-4bc8-146f-5366c29e6a86	bb843707-353b-aa7e-6dd0-2942e52d95b1
8f6581c5-d82a-4bc8-146f-5366c29e6a86	00000000-0000-0000-0001-000000000015
8f6581c5-d82a-4bc8-146f-5366c29e6a86	4a979b2a-69a0-f824-24da-bf5418e68500
8f6581c5-d82a-4bc8-146f-5366c29e6a86	82d0b0e8-f9ce-0f04-965e-b5393f486ed8
8f6581c5-d82a-4bc8-146f-5366c29e6a86	00000000-0000-0000-0001-000000000012
8f6581c5-d82a-4bc8-146f-5366c29e6a86	00000000-0000-0000-0001-000000000001
8f6581c5-d82a-4bc8-146f-5366c29e6a86	00000000-0000-0000-0001-000000000011
8f6581c5-d82a-4bc8-146f-5366c29e6a86	e82ebe9f-55ad-07c4-44eb-dd3e83cfa927
8f6581c5-d82a-4bc8-146f-5366c29e6a86	806aca8f-6b02-ee48-0d63-36a58fdb8bc9
8f6581c5-d82a-4bc8-146f-5366c29e6a86	00a7a9e5-2593-0014-6e29-0b6849a43938
8f6581c5-d82a-4bc8-146f-5366c29e6a86	5e964138-9b49-21b9-b091-7bd3b125d800
8f6581c5-d82a-4bc8-146f-5366c29e6a86	be868677-0995-799c-094e-4b1d4dd5fea1
8f6581c5-d82a-4bc8-146f-5366c29e6a86	00000000-0000-0000-0001-000000000013
8f6581c5-d82a-4bc8-146f-5366c29e6a86	5d55704d-f899-3d82-cc6d-964127f09300
8f6581c5-d82a-4bc8-146f-5366c29e6a86	d6a30e56-511f-f3b1-bcd5-b333ab8960da
8f6581c5-d82a-4bc8-146f-5366c29e6a86	e70d6b60-cae6-744e-64bb-c59c5c13906b
8f6581c5-d82a-4bc8-146f-5366c29e6a86	aea73b00-e88b-815b-8f77-6f09358cfab5
8f6581c5-d82a-4bc8-146f-5366c29e6a86	a2863997-bdb7-2109-80ba-d8697efe6e70
8f6581c5-d82a-4bc8-146f-5366c29e6a86	0f476970-32f9-eb3a-2090-0edcc01caffc
8f6581c5-d82a-4bc8-146f-5366c29e6a86	9a8ddaf2-9fbc-ccbb-8409-173da519a7e5
8f6581c5-d82a-4bc8-146f-5366c29e6a86	9c85a744-3145-a00a-019c-5cc44f768c89
e829ba5a-ee44-bc47-c011-05bef0431ecc	00a7a9e5-2593-0014-6e29-0b6849a43938
e829ba5a-ee44-bc47-c011-05bef0431ecc	a8b7fe9b-1e51-849b-0070-b2026176a71a
e829ba5a-ee44-bc47-c011-05bef0431ecc	c28d80f3-76e7-2060-e76c-bebb49cfad05
e829ba5a-ee44-bc47-c011-05bef0431ecc	e70d6b60-cae6-744e-64bb-c59c5c13906b
e829ba5a-ee44-bc47-c011-05bef0431ecc	a2863997-bdb7-2109-80ba-d8697efe6e70
e829ba5a-ee44-bc47-c011-05bef0431ecc	00000000-0000-0000-0001-000000000011
e829ba5a-ee44-bc47-c011-05bef0431ecc	8254f7d0-1ea9-a719-9d7b-e7663aa11ba3
e829ba5a-ee44-bc47-c011-05bef0431ecc	00000000-0000-0000-0001-000000000015
e829ba5a-ee44-bc47-c011-05bef0431ecc	806aca8f-6b02-ee48-0d63-36a58fdb8bc9
e829ba5a-ee44-bc47-c011-05bef0431ecc	b0175cb8-3c98-5941-e463-e388919d0762
e829ba5a-ee44-bc47-c011-05bef0431ecc	00000000-0000-0000-0001-000000000001
e829ba5a-ee44-bc47-c011-05bef0431ecc	15b95d96-27e7-1834-7f0b-9700d79b439a
e829ba5a-ee44-bc47-c011-05bef0431ecc	d6a30e56-511f-f3b1-bcd5-b333ab8960da
e829ba5a-ee44-bc47-c011-05bef0431ecc	4a979b2a-69a0-f824-24da-bf5418e68500
e829ba5a-ee44-bc47-c011-05bef0431ecc	0729a219-c037-d5d5-3f4f-af65d808593b
e829ba5a-ee44-bc47-c011-05bef0431ecc	9c85a744-3145-a00a-019c-5cc44f768c89
e829ba5a-ee44-bc47-c011-05bef0431ecc	aea73b00-e88b-815b-8f77-6f09358cfab5
e829ba5a-ee44-bc47-c011-05bef0431ecc	e82ebe9f-55ad-07c4-44eb-dd3e83cfa927
e829ba5a-ee44-bc47-c011-05bef0431ecc	1083d29d-c553-4cf2-e13d-3f6fc38efa97
e829ba5a-ee44-bc47-c011-05bef0431ecc	9a8ddaf2-9fbc-ccbb-8409-173da519a7e5
e829ba5a-ee44-bc47-c011-05bef0431ecc	0f476970-32f9-eb3a-2090-0edcc01caffc
e829ba5a-ee44-bc47-c011-05bef0431ecc	4943eff0-1c62-8438-0213-84d9c9e0c10f
e829ba5a-ee44-bc47-c011-05bef0431ecc	00000000-0000-0000-0001-000000000012
e829ba5a-ee44-bc47-c011-05bef0431ecc	bb843707-353b-aa7e-6dd0-2942e52d95b1
e829ba5a-ee44-bc47-c011-05bef0431ecc	aa19b1c2-e0e5-b34b-e144-6473f5ad329d
e829ba5a-ee44-bc47-c011-05bef0431ecc	5d55704d-f899-3d82-cc6d-964127f09300
e829ba5a-ee44-bc47-c011-05bef0431ecc	2be7da75-3682-2150-dad2-3af3ee9af1a9
e829ba5a-ee44-bc47-c011-05bef0431ecc	00000000-0000-0000-0001-000000000002
e829ba5a-ee44-bc47-c011-05bef0431ecc	be868677-0995-799c-094e-4b1d4dd5fea1
e829ba5a-ee44-bc47-c011-05bef0431ecc	82d0b0e8-f9ce-0f04-965e-b5393f486ed8
e829ba5a-ee44-bc47-c011-05bef0431ecc	5e964138-9b49-21b9-b091-7bd3b125d800
e829ba5a-ee44-bc47-c011-05bef0431ecc	00000000-0000-0000-0001-000000000013
6161e83c-370a-4bd2-94b5-40a1848675a6	00a7a9e5-2593-0014-6e29-0b6849a43938
6161e83c-370a-4bd2-94b5-40a1848675a6	a8b7fe9b-1e51-849b-0070-b2026176a71a
6161e83c-370a-4bd2-94b5-40a1848675a6	e70d6b60-cae6-744e-64bb-c59c5c13906b
6161e83c-370a-4bd2-94b5-40a1848675a6	a2863997-bdb7-2109-80ba-d8697efe6e70
6161e83c-370a-4bd2-94b5-40a1848675a6	00000000-0000-0000-0001-000000000011
6161e83c-370a-4bd2-94b5-40a1848675a6	806aca8f-6b02-ee48-0d63-36a58fdb8bc9
6161e83c-370a-4bd2-94b5-40a1848675a6	00000000-0000-0000-0001-000000000001
6161e83c-370a-4bd2-94b5-40a1848675a6	d6a30e56-511f-f3b1-bcd5-b333ab8960da
6161e83c-370a-4bd2-94b5-40a1848675a6	4a979b2a-69a0-f824-24da-bf5418e68500
6161e83c-370a-4bd2-94b5-40a1848675a6	0729a219-c037-d5d5-3f4f-af65d808593b
6161e83c-370a-4bd2-94b5-40a1848675a6	aea73b00-e88b-815b-8f77-6f09358cfab5
6161e83c-370a-4bd2-94b5-40a1848675a6	e82ebe9f-55ad-07c4-44eb-dd3e83cfa927
6161e83c-370a-4bd2-94b5-40a1848675a6	1083d29d-c553-4cf2-e13d-3f6fc38efa97
6161e83c-370a-4bd2-94b5-40a1848675a6	9a8ddaf2-9fbc-ccbb-8409-173da519a7e5
6161e83c-370a-4bd2-94b5-40a1848675a6	0f476970-32f9-eb3a-2090-0edcc01caffc
6161e83c-370a-4bd2-94b5-40a1848675a6	4943eff0-1c62-8438-0213-84d9c9e0c10f
6161e83c-370a-4bd2-94b5-40a1848675a6	00000000-0000-0000-0001-000000000012
6161e83c-370a-4bd2-94b5-40a1848675a6	bb843707-353b-aa7e-6dd0-2942e52d95b1
6161e83c-370a-4bd2-94b5-40a1848675a6	aa19b1c2-e0e5-b34b-e144-6473f5ad329d
6161e83c-370a-4bd2-94b5-40a1848675a6	5d55704d-f899-3d82-cc6d-964127f09300
6161e83c-370a-4bd2-94b5-40a1848675a6	2be7da75-3682-2150-dad2-3af3ee9af1a9
6161e83c-370a-4bd2-94b5-40a1848675a6	00000000-0000-0000-0001-000000000002
6161e83c-370a-4bd2-94b5-40a1848675a6	be868677-0995-799c-094e-4b1d4dd5fea1
6161e83c-370a-4bd2-94b5-40a1848675a6	82d0b0e8-f9ce-0f04-965e-b5393f486ed8
6161e83c-370a-4bd2-94b5-40a1848675a6	5e964138-9b49-21b9-b091-7bd3b125d800
6161e83c-370a-4bd2-94b5-40a1848675a6	00000000-0000-0000-0001-000000000013
7dbfacf0-d3be-cb73-51bb-1dc29d248909	00000000-0000-0000-0001-000000000001
7dbfacf0-d3be-cb73-51bb-1dc29d248909	00000000-0000-0000-0001-000000000002
7dbfacf0-d3be-cb73-51bb-1dc29d248909	00000000-0000-0000-0001-000000000011
7dbfacf0-d3be-cb73-51bb-1dc29d248909	00000000-0000-0000-0001-000000000012
7dbfacf0-d3be-cb73-51bb-1dc29d248909	00000000-0000-0000-0001-000000000013
7dbfacf0-d3be-cb73-51bb-1dc29d248909	e82ebe9f-55ad-07c4-44eb-dd3e83cfa927
7dbfacf0-d3be-cb73-51bb-1dc29d248909	4a979b2a-69a0-f824-24da-bf5418e68500
7dbfacf0-d3be-cb73-51bb-1dc29d248909	1083d29d-c553-4cf2-e13d-3f6fc38efa97
7dbfacf0-d3be-cb73-51bb-1dc29d248909	aa19b1c2-e0e5-b34b-e144-6473f5ad329d
7dbfacf0-d3be-cb73-51bb-1dc29d248909	a8b7fe9b-1e51-849b-0070-b2026176a71a
7dbfacf0-d3be-cb73-51bb-1dc29d248909	e70d6b60-cae6-744e-64bb-c59c5c13906b
7dbfacf0-d3be-cb73-51bb-1dc29d248909	d6a30e56-511f-f3b1-bcd5-b333ab8960da
7dbfacf0-d3be-cb73-51bb-1dc29d248909	0729a219-c037-d5d5-3f4f-af65d808593b
7dbfacf0-d3be-cb73-51bb-1dc29d248909	be868677-0995-799c-094e-4b1d4dd5fea1
7dbfacf0-d3be-cb73-51bb-1dc29d248909	2be7da75-3682-2150-dad2-3af3ee9af1a9
7dbfacf0-d3be-cb73-51bb-1dc29d248909	806aca8f-6b02-ee48-0d63-36a58fdb8bc9
7dbfacf0-d3be-cb73-51bb-1dc29d248909	aea73b00-e88b-815b-8f77-6f09358cfab5
7dbfacf0-d3be-cb73-51bb-1dc29d248909	bb843707-353b-aa7e-6dd0-2942e52d95b1
7dbfacf0-d3be-cb73-51bb-1dc29d248909	82d0b0e8-f9ce-0f04-965e-b5393f486ed8
7dbfacf0-d3be-cb73-51bb-1dc29d248909	a2863997-bdb7-2109-80ba-d8697efe6e70
7dbfacf0-d3be-cb73-51bb-1dc29d248909	00a7a9e5-2593-0014-6e29-0b6849a43938
7dbfacf0-d3be-cb73-51bb-1dc29d248909	9a8ddaf2-9fbc-ccbb-8409-173da519a7e5
7dbfacf0-d3be-cb73-51bb-1dc29d248909	4943eff0-1c62-8438-0213-84d9c9e0c10f
7dbfacf0-d3be-cb73-51bb-1dc29d248909	5e964138-9b49-21b9-b091-7bd3b125d800
7dbfacf0-d3be-cb73-51bb-1dc29d248909	5d55704d-f899-3d82-cc6d-964127f09300
7dbfacf0-d3be-cb73-51bb-1dc29d248909	7cdc3a3b-54f1-1860-58c7-c9b0667fba95
777037ab-4fbc-1469-6a81-1a1d38f7f07e	00000000-0000-0000-0001-000000000001
777037ab-4fbc-1469-6a81-1a1d38f7f07e	00000000-0000-0000-0001-000000000002
777037ab-4fbc-1469-6a81-1a1d38f7f07e	00000000-0000-0000-0001-000000000011
777037ab-4fbc-1469-6a81-1a1d38f7f07e	00000000-0000-0000-0001-000000000012
777037ab-4fbc-1469-6a81-1a1d38f7f07e	00000000-0000-0000-0001-000000000013
777037ab-4fbc-1469-6a81-1a1d38f7f07e	e82ebe9f-55ad-07c4-44eb-dd3e83cfa927
777037ab-4fbc-1469-6a81-1a1d38f7f07e	4a979b2a-69a0-f824-24da-bf5418e68500
777037ab-4fbc-1469-6a81-1a1d38f7f07e	1083d29d-c553-4cf2-e13d-3f6fc38efa97
777037ab-4fbc-1469-6a81-1a1d38f7f07e	aa19b1c2-e0e5-b34b-e144-6473f5ad329d
777037ab-4fbc-1469-6a81-1a1d38f7f07e	a8b7fe9b-1e51-849b-0070-b2026176a71a
777037ab-4fbc-1469-6a81-1a1d38f7f07e	e70d6b60-cae6-744e-64bb-c59c5c13906b
777037ab-4fbc-1469-6a81-1a1d38f7f07e	d6a30e56-511f-f3b1-bcd5-b333ab8960da
777037ab-4fbc-1469-6a81-1a1d38f7f07e	0729a219-c037-d5d5-3f4f-af65d808593b
777037ab-4fbc-1469-6a81-1a1d38f7f07e	be868677-0995-799c-094e-4b1d4dd5fea1
777037ab-4fbc-1469-6a81-1a1d38f7f07e	2be7da75-3682-2150-dad2-3af3ee9af1a9
777037ab-4fbc-1469-6a81-1a1d38f7f07e	806aca8f-6b02-ee48-0d63-36a58fdb8bc9
777037ab-4fbc-1469-6a81-1a1d38f7f07e	aea73b00-e88b-815b-8f77-6f09358cfab5
777037ab-4fbc-1469-6a81-1a1d38f7f07e	bb843707-353b-aa7e-6dd0-2942e52d95b1
777037ab-4fbc-1469-6a81-1a1d38f7f07e	82d0b0e8-f9ce-0f04-965e-b5393f486ed8
777037ab-4fbc-1469-6a81-1a1d38f7f07e	a2863997-bdb7-2109-80ba-d8697efe6e70
777037ab-4fbc-1469-6a81-1a1d38f7f07e	00a7a9e5-2593-0014-6e29-0b6849a43938
777037ab-4fbc-1469-6a81-1a1d38f7f07e	9a8ddaf2-9fbc-ccbb-8409-173da519a7e5
777037ab-4fbc-1469-6a81-1a1d38f7f07e	4943eff0-1c62-8438-0213-84d9c9e0c10f
777037ab-4fbc-1469-6a81-1a1d38f7f07e	5e964138-9b49-21b9-b091-7bd3b125d800
777037ab-4fbc-1469-6a81-1a1d38f7f07e	5d55704d-f899-3d82-cc6d-964127f09300
777037ab-4fbc-1469-6a81-1a1d38f7f07e	7cdc3a3b-54f1-1860-58c7-c9b0667fba95
777037ab-4fbc-1469-6a81-1a1d38f7f07e	ae7835aa-14fa-0ad1-ef38-d1e7d59b5c9c
\.


--
-- Data for Name: offer_versions; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.offer_versions (id, offer_id, version, resource_id, published_at, superseded_at, created_at, price_cents, currency, units_per_acceptance, per_booking_cap, policies, conditions, class_project_id) FROM stdin;
00000000-0000-0000-0003-000000000001	00000000-0000-0000-0002-000000000001	1	00000000-0000-0000-0001-000000000001	2026-12-31 15:12:06.408383+00	2026-12-31 15:12:07.474228+00	2026-12-31 15:12:06.408383+00	0	usd	1	1	{"use": {"kind": "none"}, "change": {"kind": "none"}, "expiry": {"kind": "never"}, "refund": {"kind": "keep_fee_with_admin_exception"}}	[]	\N
9bc4069a-f0a7-0026-3a84-aeb0d0732995	00000000-0000-0000-0002-000000000001	2	\N	2026-12-31 15:12:07.474228+00	2026-12-31 15:12:07.570398+00	2026-12-31 15:12:07.474228+00	0	usd	1	1	{"use": {"kind": "none"}, "change": {"kind": "none"}, "expiry": {"kind": "never"}, "refund": {"kind": "keep_fee_with_admin_exception"}}	[]	\N
2f570c64-dad4-c0aa-5848-3219eb752c76	00000000-0000-0000-0002-000000000001	3	\N	2026-12-31 15:12:07.570398+00	2026-12-31 15:12:08.271765+00	2026-12-31 15:12:07.570398+00	0	usd	1	1	{"use": {"kind": "none"}, "change": {"kind": "none"}, "expiry": {"kind": "never"}, "refund": {"kind": "keep_fee_with_admin_exception"}}	[]	\N
8f6581c5-d82a-4bc8-146f-5366c29e6a86	00000000-0000-0000-0002-000000000001	4	\N	2026-12-31 15:12:08.271765+00	2026-12-31 15:12:08.580077+00	2026-12-31 15:12:08.271765+00	0	usd	1	1	{"use": {"kind": "none"}, "change": {"kind": "none"}, "expiry": {"kind": "never"}, "refund": {"kind": "keep_fee_with_admin_exception"}}	[]	\N
e829ba5a-ee44-bc47-c011-05bef0431ecc	00000000-0000-0000-0002-000000000001	5	\N	2026-12-31 15:12:08.580077+00	2026-12-31 15:12:09.468125+00	2026-12-31 15:12:08.580077+00	0	usd	1	1	{"use": {"kind": "none"}, "change": {"kind": "none"}, "expiry": {"kind": "never"}, "refund": {"kind": "keep_fee_with_admin_exception"}, "allowances": [{"units": 200, "labels": {"bulk": true}, "resource": "email sending", "lifted_by": [{"kind": "holder_has_verified_domain"}]}]}	[]	\N
00000000-0000-0000-0003-000000000002	00000000-0000-0000-0002-000000000002	1	00000000-0000-0000-0001-000000000001	2026-12-31 15:12:06.408383+00	\N	2026-12-31 15:12:06.408383+00	0	usd	1	1	{"expiry": {"kind": "never"}, "refund": {"kind": "none"}}	[{"kind": "holder_is_offerer"}]	\N
00000000-0000-0000-0003-000000000003	00000000-0000-0000-0002-000000000003	1	00000000-0000-0000-0001-000000000002	2026-12-31 15:12:06.408383+00	\N	2026-12-31 15:12:06.408383+00	0	usd	1	1	{"expiry": {"kind": "never"}, "refund": {"kind": "none"}}	[{"kind": "holder_is_offerer"}]	\N
00000000-0000-0000-0003-000000000011	00000000-0000-0000-0002-000000000011	1	00000000-0000-0000-0001-000000000011	2026-12-31 15:12:06.408383+00	\N	2026-12-31 15:12:06.408383+00	0	usd	1	1	{"expiry": {"kind": "never"}, "refund": {"kind": "none"}}	[{"kind": "holder_is_offerer"}]	\N
00000000-0000-0000-0003-000000000012	00000000-0000-0000-0002-000000000012	1	00000000-0000-0000-0001-000000000012	2026-12-31 15:12:06.408383+00	\N	2026-12-31 15:12:06.408383+00	0	usd	1	1	{"expiry": {"kind": "never"}, "refund": {"kind": "none"}}	[{"kind": "holder_is_offerer"}]	\N
00000000-0000-0000-0003-000000000013	00000000-0000-0000-0002-000000000013	1	00000000-0000-0000-0001-000000000013	2026-12-31 15:12:06.408383+00	\N	2026-12-31 15:12:06.408383+00	0	usd	1	1	{"expiry": {"kind": "never"}, "refund": {"kind": "none"}}	[{"kind": "holder_is_offerer"}]	\N
00000000-0000-0000-0003-000000000014	00000000-0000-0000-0002-000000000014	1	00000000-0000-0000-0001-000000000014	2026-12-31 15:12:06.408383+00	\N	2026-12-31 15:12:06.408383+00	0	usd	1	1	{"expiry": {"kind": "never"}, "refund": {"kind": "none"}}	[{"kind": "holder_is_offerer"}]	\N
00000000-0000-0000-0003-000000000015	00000000-0000-0000-0002-000000000015	1	00000000-0000-0000-0001-000000000015	2026-12-31 15:12:06.408383+00	\N	2026-12-31 15:12:06.408383+00	0	usd	1	1	{"expiry": {"kind": "never"}, "refund": {"kind": "none"}}	[{"kind": "holder_is_offerer"}]	\N
00000000-0000-0001-0003-000000000001	00000000-0000-0001-0002-000000000001	1	00000000-0000-0001-0001-000000000001	2026-12-31 15:12:06.497433+00	\N	2026-12-31 15:12:06.497433+00	0	usd	1	1	{"expiry": {"kind": "never"}, "refund": {"kind": "none"}}	[{"kind": "holder_is_offerer"}]	\N
b0f65e0b-d494-efe3-bc10-e5c45b7c386f	678c9d56-aac7-01e1-b799-1e68de24830f	1	e0e080b3-b1a9-4f2c-0ab8-9cbd6ad9d070	2026-12-31 15:12:08.454807+00	\N	2026-12-31 15:12:08.454807+00	0	usd	1	1	{"expiry": {"kind": "never"}, "refund": {"kind": "none"}}	[{"kind": "holder_is_offerer"}]	\N
6161e83c-370a-4bd2-94b5-40a1848675a6	00000000-0000-0000-0002-000000000001	6	\N	2026-12-31 15:12:09.468125+00	2026-12-31 15:12:10.289075+00	2026-12-31 15:12:09.468125+00	0	usd	1	1	{"use": {"kind": "none"}, "change": {"kind": "none"}, "expiry": {"kind": "never"}, "refund": {"kind": "keep_fee_with_admin_exception"}, "allowances": [{"units": 200, "labels": {"bulk": true}, "resource": "email sending", "lifted_by": [{"kind": "holder_has_verified_domain"}]}]}	[]	\N
7dbfacf0-d3be-cb73-51bb-1dc29d248909	00000000-0000-0000-0002-000000000001	7	\N	2026-12-31 15:12:10.289075+00	2026-12-31 15:12:10.448792+00	2026-12-31 15:12:10.289075+00	0	usd	1	1	{"use": {"kind": "none"}, "change": {"kind": "none"}, "expiry": {"kind": "never"}, "refund": {"kind": "keep_fee_with_admin_exception"}, "allowances": [{"units": 200, "labels": {"bulk": true}, "resource": "email sending", "lifted_by": [{"kind": "holder_has_verified_domain"}]}]}	[]	\N
777037ab-4fbc-1469-6a81-1a1d38f7f07e	00000000-0000-0000-0002-000000000001	8	\N	2026-12-31 15:12:10.448792+00	\N	2026-12-31 15:12:10.448792+00	0	usd	1	1	{"use": {"kind": "none"}, "change": {"kind": "none"}, "expiry": {"kind": "never"}, "refund": {"kind": "keep_fee_with_admin_exception"}, "allowances": [{"units": 200, "labels": {"bulk": true}, "resource": "email sending", "lifted_by": [{"kind": "holder_has_verified_domain"}]}]}	[]	\N
\.


--
-- Data for Name: offers; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.offers (id, name, created_at, removed_at) FROM stdin;
00000000-0000-0000-0002-000000000001	Solo	2026-12-31 15:12:06.408383+00	\N
00000000-0000-0000-0002-000000000002	Platform payment processing	2026-12-31 15:12:06.408383+00	\N
00000000-0000-0000-0002-000000000003	Platform email sending	2026-12-31 15:12:06.408383+00	\N
00000000-0000-0000-0002-000000000011	Platform run offer-publishing	2026-12-31 15:12:06.408383+00	\N
00000000-0000-0000-0002-000000000012	Platform run program-creation	2026-12-31 15:12:06.408383+00	\N
00000000-0000-0000-0002-000000000013	Platform run program-setup	2026-12-31 15:12:06.408383+00	\N
00000000-0000-0000-0002-000000000014	Platform run session-creation	2026-12-31 15:12:06.408383+00	\N
00000000-0000-0000-0002-000000000015	Platform run event-creation	2026-12-31 15:12:06.408383+00	\N
00000000-0000-0001-0002-000000000001	Platform operator right	2026-12-31 15:12:06.497433+00	\N
678c9d56-aac7-01e1-b799-1e68de24830f	Platform new studio signup	2026-12-31 15:12:08.454807+00	\N
\.


--
-- Data for Name: outcome_definitions; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.outcome_definitions (id, name, description, schema, created_at, updated_at) FROM stdin;
\.


--
-- Data for Name: passkeys; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.passkeys (id, user_id, credential_id, public_key, sign_count, device_name, created_at, last_used_at) FROM stdin;
\.


--
-- Data for Name: payments; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.payments (id, user_id, currency, status, stripe_payment_intent_id, stripe_payment_method_id, metadata, created_at, updated_at, completed_at, error_message, amount_cents, refund_owed_cents, refunded_cents, refund_seq, refund_increments, instalment_seq, instalment_count, due_date, stripe_schedule_id, platform_fee_cents, platform_fee_refunded_cents, platform_offer_version_id, platform_payment_plan_id, offer_version_id, entitlement_id) FROM stdin;
\.


--
-- Data for Name: platform_settings; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.platform_settings (key, value, description, default_note, updated_at, updated_by) FROM stdin;
inert_tenant_days	\N	How long a tenant may sit unused before `registry tenant inert` reports it as abandoned. Set to 0 for never.	Not set: 90 days.	2026-12-31 15:12:05.507724+00	\N
signups_per_ip_per_day	\N	How many studios may be created from one IP address in any rolling 24 hours. Applies to public signup only. Set to 0 to refuse every signup.	Not set: 1 a day.	2026-12-31 15:12:08.423098+00	\N
\.


--
-- Data for Name: program_types; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.program_types (id, slug, name, config, created_at, updated_at) FROM stdin;
ebbc94a4-71ff-426e-b8b3-27917aaee435	afterschool	After School Program	{"standard_times": {"friday": "15:00", "monday": "15:00", "tuesday": "15:00", "thursday": "15:00", "wednesday": "14:00"}, "session_pattern": "weekly_for_x_weeks"}	2026-12-31 15:12:02.995181+00	2026-12-31 15:12:08.385237
c6ec66c5-0d24-47bf-b45b-ea17f1488f10	summer-camp	Summer Camp	{"standard_times": {"end": "15:00", "start": "09:00"}, "session_pattern": "daily_for_x_days"}	2026-12-31 15:12:02.995181+00	2026-12-31 15:12:08.385237
\.


--
-- Data for Name: projects; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.projects (id, name, slug, metadata, notes, created_at, updated_at, program_type_slug, status, seats_per_occurrence) FROM stdin;
\.


--
-- Data for Name: resources; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.resources (id, name, kind, capacity, created_at, event_id, waitlist, limits) FROM stdin;
00000000-0000-0000-0001-000000000001	payment processing	unbounded	\N	2026-12-31 15:12:06.408383+00	\N	{"kind": "none"}	[]
00000000-0000-0000-0001-000000000002	email sending	unbounded	\N	2026-12-31 15:12:06.408383+00	\N	{"kind": "none"}	[]
00000000-0000-0000-0001-000000000011	run:offer-publishing	unbounded	\N	2026-12-31 15:12:06.408383+00	\N	{"kind": "none"}	[]
00000000-0000-0000-0001-000000000012	run:program-creation	unbounded	\N	2026-12-31 15:12:06.408383+00	\N	{"kind": "none"}	[]
00000000-0000-0000-0001-000000000013	run:program-setup	unbounded	\N	2026-12-31 15:12:06.408383+00	\N	{"kind": "none"}	[]
00000000-0000-0000-0001-000000000014	run:session-creation	unbounded	\N	2026-12-31 15:12:06.408383+00	\N	{"kind": "none"}	[]
00000000-0000-0000-0001-000000000015	run:event-creation	unbounded	\N	2026-12-31 15:12:06.408383+00	\N	{"kind": "none"}	[]
00000000-0000-0001-0001-000000000001	operator	unbounded	\N	2026-12-31 15:12:06.497433+00	\N	{"kind": "none"}	[]
c28d80f3-76e7-2060-e76c-bebb49cfad05	run:__default__	unbounded	\N	2026-12-31 15:12:07.474228+00	\N	{"kind": "none"}	[]
e82ebe9f-55ad-07c4-44eb-dd3e83cfa927	run:admin-dashboard	unbounded	\N	2026-12-31 15:12:07.474228+00	\N	{"kind": "none"}	[]
e6a08b86-ff05-b3ee-0094-f303ee2e1dcb	run:admin-drop-approval	unbounded	\N	2026-12-31 15:12:07.474228+00	\N	{"kind": "none"}	[]
38071009-96e5-8856-8ab3-eeb4cf635be7	run:admin-transfer-approval	unbounded	\N	2026-12-31 15:12:07.474228+00	\N	{"kind": "none"}	[]
4a979b2a-69a0-f824-24da-bf5418e68500	run:attendance-check	unbounded	\N	2026-12-31 15:12:07.474228+00	\N	{"kind": "none"}	[]
be067612-3b3f-14d7-cc9d-e7dcbac4cb2e	run:drop-request-processing	unbounded	\N	2026-12-31 15:12:07.474228+00	\N	{"kind": "none"}	[]
1083d29d-c553-4cf2-e13d-3f6fc38efa97	run:entitlement-change	unbounded	\N	2026-12-31 15:12:07.474228+00	\N	{"kind": "none"}	[]
aa19b1c2-e0e5-b34b-e144-6473f5ad329d	run:entitlement-refund	unbounded	\N	2026-12-31 15:12:07.474228+00	\N	{"kind": "none"}	[]
a8b7fe9b-1e51-849b-0070-b2026176a71a	run:entitlement-stripe-move	unbounded	\N	2026-12-31 15:12:07.474228+00	\N	{"kind": "none"}	[]
e70d6b60-cae6-744e-64bb-c59c5c13906b	run:in-studio-booking	unbounded	\N	2026-12-31 15:12:07.474228+00	\N	{"kind": "none"}	[]
d6a30e56-511f-f3b1-bcd5-b333ab8960da	run:in-studio-class-setup	unbounded	\N	2026-12-31 15:12:07.474228+00	\N	{"kind": "none"}	[]
0729a219-c037-d5d5-3f4f-af65d808593b	run:in-studio-day-view	unbounded	\N	2026-12-31 15:12:07.474228+00	\N	{"kind": "none"}	[]
be868677-0995-799c-094e-4b1d4dd5fea1	run:in-studio-schedule	unbounded	\N	2026-12-31 15:12:07.474228+00	\N	{"kind": "none"}	[]
8254f7d0-1ea9-a719-9d7b-e7663aa11ba3	run:location-creation	unbounded	\N	2026-12-31 15:12:07.474228+00	\N	{"kind": "none"}	[]
2be7da75-3682-2150-dad2-3af3ee9af1a9	run:location-management	unbounded	\N	2026-12-31 15:12:07.474228+00	\N	{"kind": "none"}	[]
15b95d96-27e7-1834-7f0b-9700d79b439a	run:outcome-definition-creation	unbounded	\N	2026-12-31 15:12:07.474228+00	\N	{"kind": "none"}	[]
7b1bbb1c-53c6-4a52-6575-8b2d0d57ff35	run:parent-drop-request	unbounded	\N	2026-12-31 15:12:07.474228+00	\N	{"kind": "none"}	[]
d7a0cd48-f5a3-dbf7-759f-782c2feaacb6	run:parent-transfer-request	unbounded	\N	2026-12-31 15:12:07.474228+00	\N	{"kind": "none"}	[]
806aca8f-6b02-ee48-0d63-36a58fdb8bc9	run:platform-fee-refund-exception	unbounded	\N	2026-12-31 15:12:07.474228+00	\N	{"kind": "none"}	[]
d05e6a7f-e875-07c4-bae6-660adfd00086	run:pricing-plan-creation	unbounded	\N	2026-12-31 15:12:07.474228+00	\N	{"kind": "none"}	[]
b0175cb8-3c98-5941-e463-e388919d0762	run:program-creation-enhanced	unbounded	\N	2026-12-31 15:12:07.474228+00	\N	{"kind": "none"}	[]
aea73b00-e88b-815b-8f77-6f09358cfab5	run:program-location-assignment	unbounded	\N	2026-12-31 15:12:07.474228+00	\N	{"kind": "none"}	[]
bb843707-353b-aa7e-6dd0-2942e52d95b1	run:program-type-management	unbounded	\N	2026-12-31 15:12:07.474228+00	\N	{"kind": "none"}	[]
9c85a744-3145-a00a-019c-5cc44f768c89	run:project-creation	unbounded	\N	2026-12-31 15:12:07.474228+00	\N	{"kind": "none"}	[]
38f8503d-9732-ae5a-c9aa-c9e30e7b9f56	run:summer-camp-registration	unbounded	\N	2026-12-31 15:12:07.474228+00	\N	{"kind": "none"}	[]
0f476970-32f9-eb3a-2090-0edcc01caffc	run:template-editor	unbounded	\N	2026-12-31 15:12:07.474228+00	\N	{"kind": "none"}	[]
82d0b0e8-f9ce-0f04-965e-b5393f486ed8	run:tenant-storefront	unbounded	\N	2026-12-31 15:12:07.474228+00	\N	{"kind": "none"}	[]
64a006c9-0410-de32-4ae3-14173289c70a	run:transfer-request-processing	unbounded	\N	2026-12-31 15:12:07.474228+00	\N	{"kind": "none"}	[]
a2863997-bdb7-2109-80ba-d8697efe6e70	run:user-creation	unbounded	\N	2026-12-31 15:12:07.474228+00	\N	{"kind": "none"}	[]
00a7a9e5-2593-0014-6e29-0b6849a43938	run:workflow-creation	unbounded	\N	2026-12-31 15:12:07.474228+00	\N	{"kind": "none"}	[]
9a8ddaf2-9fbc-ccbb-8409-173da519a7e5	run:entitlement-decision	unbounded	\N	2026-12-31 15:12:07.570398+00	\N	{"kind": "none"}	[]
4943eff0-1c62-8438-0213-84d9c9e0c10f	run:makeup-booking	unbounded	\N	2026-12-31 15:12:07.570398+00	\N	{"kind": "none"}	[]
5e964138-9b49-21b9-b091-7bd3b125d800	run:session-checkout	unbounded	\N	2026-12-31 15:12:07.570398+00	\N	{"kind": "none"}	[]
5d55704d-f899-3d82-cc6d-964127f09300	run:session-setup	unbounded	\N	2026-12-31 15:12:07.570398+00	\N	{"kind": "none"}	[]
e0e080b3-b1a9-4f2c-0ab8-9cbd6ad9d070	new studio signup	unbounded	\N	2026-12-31 15:12:08.454807+00	\N	{"kind": "none"}	[{"meter": "tenant_signups", "units": 10, "counts": "everyone", "period": {"kind": "day", "zone": "America/New_York"}, "when_full": "waitlist", "offer_hold_hours": 48}]
bd57ec6e-7b6c-c8ba-3f35-029b9f5b8d1f	claude connector	unbounded	\N	2026-12-31 15:12:08.939136+00	\N	{"kind": "none"}	[]
7cdc3a3b-54f1-1860-58c7-c9b0667fba95	run:page-editor	unbounded	\N	2026-12-31 15:12:10.289075+00	\N	{"kind": "none"}	[]
ae7835aa-14fa-0ad1-ef38-d1e7d59b5c9c	run:offer-withdrawal	unbounded	\N	2026-12-31 15:12:10.448792+00	\N	{"kind": "none"}	[]
\.


--
-- Data for Name: subscription_events; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.subscription_events (id, tenant_id, stripe_event_id, event_type, event_data, processed_at, processing_status) FROM stdin;
\.


--
-- Data for Name: templates; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.templates (id, name, slug, content, metadata, notes, created_at, updated_at) FROM stdin;
3721ec76-e240-4bc9-9f83-da064587dd4d	tenant-storefront/program-listing	tenant-storefront-program-listing	% layout 'app';\n% stash no_container => 1, enable_background_effects => 1;\n\n<div class="landing-page">\n  <!-- Hero: The Why -->\n  <section class="landing-hero">\n    <h1>Your art deserves a real business.</h1>\n    <p class="landing-hero-subtitle">\n      Everything you need to fill classes, get paid, and stay organized\n      -- so you can get back to making art.\n    </p>\n    <div class="landing-cta-container">\n      <a href="<%= url_for('workflow_start', workflow => 'tenant-signup') %>" class="landing-cta-button">\n        Get Started\n      </a>\n    </div>\n  </section>\n\n  <!-- Problem Cards: The How -->\n  <section class="landing-features">\n    <div class="landing-features-container">\n      <h2>Less paperwork. More studio time.</h2>\n      <div class="landing-features-grid" style="grid-template-columns: repeat(3, 1fr);">\n        <article class="landing-feature-card">\n          <h3 class="landing-feature-title">Fill your classes without the hustle</h3>\n          <p class="landing-feature-description">\n            Parents find your programs and register online -- no back-and-forth\n            emails or paper forms.\n          </p>\n        </article>\n        <article class="landing-feature-card">\n          <h3 class="landing-feature-title">Get paid before class starts</h3>\n          <p class="landing-feature-description">\n            Online payments at registration. No chasing checks, no awkward reminders.\n          </p>\n        </article>\n        <article class="landing-feature-card">\n          <h3 class="landing-feature-title">One place for all of it</h3>\n          <p class="landing-feature-description">\n            Scheduling, attendance, waitlists, and families with three kids -- handled.\n          </p>\n        </article>\n        <article class="landing-feature-card">\n          <h3 class="landing-feature-title">Keep parents in the loop</h3>\n          <p class="landing-feature-description">\n            Automatic updates and notifications so you're not writing the same\n            email twelve times.\n          </p>\n        </article>\n        <article class="landing-feature-card">\n          <h3 class="landing-feature-title">See how your business is doing</h3>\n          <p class="landing-feature-description">\n            Plain-English reports on revenue, enrollment, and trends.\n            No spreadsheet required.\n          </p>\n        </article>\n        <article class="landing-feature-card">\n          <h3 class="landing-feature-title">Grow when you're ready</h3>\n          <p class="landing-feature-description">\n            Add instructors, locations, and programs without adding chaos.\n          </p>\n        </article>\n      </div>\n    </div>\n  </section>\n\n  <!-- Alignment: The Trust -->\n  <section class="landing-features">\n    <div class="landing-features-container" style="text-align: center;">\n      <h2>Free to Start</h2>\n      <p class="landing-hero-subtitle">\n        There are no monthly fees, no set up fees.\n        % if (defined( my $rate = platform_rate_percent )) {\n        We have a <%= $rate %>% revenue share, so we only make\n        money when you do.\n        % }\n        Our entire job is to help you succeed!\n      </p>\n      <div class="landing-cta-container">\n        <a href="<%= url_for('workflow_start', workflow => 'tenant-signup') %>" class="landing-cta-button">\n          Get Started\n        </a>\n      </div>\n    </div>\n  </section>\n\n  <footer style="text-align: center; padding: var(--space-8); color: var(--landing-text-secondary); font-size: var(--font-size-sm);">\n    <p>A <strong>Tamarou</strong> &amp; <strong>Super Awesome Cool Pottery</strong> project</p>\n  </footer>\n</div>	{}	Registry tenant landing page for Jordan (art teacher) user journey	2026-12-31 15:12:04.172388+00	2026-12-31 15:12:04.228109+00
\.


--
-- Data for Name: tenant_brands; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.tenant_brands (tenant_id, display_name, accent_color, logo, logo_type, logo_sha256, updated_at, updated_by) FROM stdin;
00000000-0000-0000-0000-000000000000	Tiny Art Empire	\N	\N	\N	\N	2026-12-31 15:12:09.535748+00	\N
\.


--
-- Data for Name: tenant_domains; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.tenant_domains (id, tenant_id, domain, status, is_primary, render_domain_id, verification_error, verified_at, created_at, updated_at) FROM stdin;
\.


--
-- Data for Name: tenant_profiles; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.tenant_profiles (tenant_id, description, created_at, billing_email, billing_phone, billing_address, organization_type) FROM stdin;
\.


--
-- Data for Name: tenant_users; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.tenant_users (tenant_id, user_id, is_primary, created_at, role) FROM stdin;
00000000-0000-0000-0000-000000000000	7246e5da-765f-43c9-88e6-780e22a31926	t	2026-12-31 15:12:04.539255+00	admin
\.


--
-- Data for Name: tenants; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.tenants (id, name, slug, created_at, canonical_domain, magic_link_expiry_hours, stripe_connect_account_id, stripe_charges_enabled, stripe_details_submitted, created_from_ip, stripe_customer_id, message_reach) FROM stdin;
00000000-0000-0000-0000-000000000000	Registry Platform	registry	2026-12-31 15:12:03.795881+00	\N	1	\N	f	f	\N	\N	\N
\.


--
-- Data for Name: theme_pages; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.theme_pages (id, page, source, base_version, saved_by, saved_at) FROM stdin;
\.


--
-- Data for Name: theme_settings; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.theme_settings (only_row, version, is_own) FROM stdin;
t	1	f
\.


--
-- Data for Name: user_preferences; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.user_preferences (id, user_id, preference_key, preference_value, created_at, updated_at) FROM stdin;
\.


--
-- Data for Name: user_profiles; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.user_profiles (user_id, email, name, phone, data, created_at) FROM stdin;
d10705b3-e6f5-4ec3-9f9c-74bcdaaceea7	system@tinyartempire.com	System	\N	\N	2026-12-31 15:12:04.133077+00
7246e5da-765f-43c9-88e6-780e22a31926	admin@registry.platform	Platform Admin	\N	\N	2026-12-31 15:12:04.539255+00
\.


--
-- Data for Name: users; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.users (id, username, passhash, created_at, birth_date, user_type, grade, email_verified_at, invite_pending, deactivated_at, finances) FROM stdin;
d10705b3-e6f5-4ec3-9f9c-74bcdaaceea7	system	nologin	2026-12-31 15:12:04.131591+00	\N	parent	\N	\N	f	\N	f
7246e5da-765f-43c9-88e6-780e22a31926	platform_admin	$2b$12$DummyHashForSystemUser	2026-12-31 15:12:04.539255+00	\N	admin	\N	\N	f	\N	f
\.


--
-- Data for Name: waitlist_entries; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.waitlist_entries (id, resource_id, family_member_id, payer_user_id, joined_at, state, hold_id, workflow_run_id, offered_at, name, email, studio_name, place_day, offer_expires_at, offer_token_hash, tenant_id) FROM stdin;
\.


--
-- Data for Name: webhook_events; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.webhook_events (id, stripe_event_id, event_type, received_at, processed_at, account, tenant_id, payload) FROM stdin;
\.


--
-- Data for Name: workflow_run_steps; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.workflow_run_steps (id, run_id, step, processed_at, person_id, client_id, job, outcome) FROM stdin;
\.


--
-- Data for Name: workflow_runs; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.workflow_runs (id, workflow_id, latest_step_id, continuation_id, user_id, data, created_at) FROM stdin;
\.


--
-- Data for Name: workflow_steps; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.workflow_steps (id, slug, description, workflow_id, template_id, metadata, depends_on, created_at, updated_at, class, outcome_definition_id, label) FROM stdin;
\.


--
-- Data for Name: workflows; Type: TABLE DATA; Schema: registry; Owner: postgres
--

COPY registry.workflows (id, slug, name, description, first_step, created_at, updated_at, roles, public, authored_by, disabled_at, requires_holding) FROM stdin;
\.


--
-- Data for Name: changes; Type: TABLE DATA; Schema: sqitch; Owner: postgres
--

COPY sqitch.changes (change_id, script_hash, change, project, note, committed_at, committer_name, committer_email, planned_at, planner_name, planner_email) FROM stdin;
c9235c00bc368836d5323cd4b98cadfa673aa00e	a363697ff7f1f2ad0642dfc426f003e430fbb342	users	registry	initial creation of users table and basic schema etc	2026-12-31 15:12:02.745084+00	root	root@vm	2024-05-13 17:21:58+00	Chris Prather	chris@prather.org
2960f6c6a1df94ef7f1c75a036db14aefe121bc5	978d2b0afaad7749217fc4bf998d858c91cb9e93	workflows	registry	add workflows\n\nWorkflows define a sequence of steps to be executed. We process each step and record the outcome in a workflow run.	2026-12-31 15:12:02.777413+00	root	root@vm	2024-05-13 17:30:35+00	Chris Prather	chris@prather.org
2abd1a15dc06e9db731062527f8541e8c79ffb6f	24d73f7d6572fe110f256ca48b0a2a48dfafa96b	tenant-on-boarding	registry	create an onboarding workflow for tenants	2026-12-31 15:12:02.809057+00	root	root@vm	2024-05-20 21:00:32+00	Chris Prather	chris@prather.org
2f7ae3c1f6f41d31425a9ba8fa21f2e73560115c	707b1c42fa45736727df395e145cbf439387c241	schema-based-multitennancy	registry	add the tools to do the schema-based multi-tenancy	2026-12-31 15:12:02.838258+00	root	root@vm	2024-05-21 01:43:52+00	Chris Prather	chris@prather.org
5920ebcdc5fd6c9478af9fb1e435aedd26b5b5ce	3020bd64a1a510456cf157551ff7d475b0f916ef	events-and-sessions	registry	Add events and sessions to the system	2026-12-31 15:12:02.873263+00	root	root@vm	2024-05-31 03:36:11+00	Chris Prather	chris.prather@tamarou.com
72bea40753b0250624322f67c9a64fe479f02df7	67a0442cd1589b353394cbd451cca098bb8e8634	edit-template-workflow	registry	default workflow for editing templates	2026-12-31 15:12:02.895678+00	root	root@vm	2025-02-11 23:59:19+00	Chris Prather	chris.prather@tamarou.com
daf665c0e9b4b1255a0cf09bb88e322f6609b59f	db62b982c609c21307787f014f58577662cca0cd	outcomes	registry	add outcome definitions	2026-12-31 15:12:02.920318+00	root	root@vm	2025-02-21 06:45:47+00	Chris Prather	chris.prather@tamarou.com
c0bb268a4a0c27a97351166c95d50a5f6d73d0ae	7d3e7133c01ac03e83020ba1578259ec444584cd	summer-camp-module	registry	add summer-camp-module	2026-12-31 15:12:02.956496+00	root	root@vm	2025-02-22 04:38:37+00	Chris Prather	chris.prather@tamarou.com
6d1c676dccf7787d99a54edd3ec556193ff0562d	464a90d2ef6e7939e38fa2717439f3796e2f6936	fix-tenant-workflows	registry	Fix tenant workflows to include first_step	2026-12-31 15:12:02.984066+00	root	root@vm	2025-03-22 18:57:13+00	Chris Prather	chris.prather@tamarou.com
4d1cce9dd15eadfe664b1a909c36f1afd6d943f2	7851550d6b87474630cd02469c9772024987ce32	program-types	registry	Add program types configuration system	2026-12-31 15:12:03.015884+00	root	root@vm	2025-01-27 12:00:00+00	Claude	noreply@anthropic.com
ac009951a991475b6b82050987874c5e1562b227	e79fc2deea1f57838d388bd3effc672f3d9de20b	enhanced-pricing-model	registry	Transform pricing to flexible pricing_plans with multiple tiers per session	2026-12-31 15:12:03.05156+00	root	root@vm	2025-01-27 12:30:00+00	Claude	noreply@anthropic.com
ca85da23e2f52eb6ef3b500530d301617d8d64d3	6e636122ad2b14731a616bee3fb8d06083559358	attendance-tracking	registry	Add attendance tracking infrastructure	2026-12-31 15:12:03.082758+00	root	root@vm	2025-01-27 13:00:00+00	Claude	noreply@anthropic.com
9478a08db15d08f6fae783493e14eb2348a478a4	1b0a9ae93451b1aad3fcad727c30430146b39669	waitlist-management	registry	Add waitlist functionality to enrollment system	2026-12-31 15:12:03.116754+00	root	root@vm	2025-01-27 13:30:00+00	Claude	noreply@anthropic.com
125881c219bfb9b9053e66b6b5fb5fdb720a1ee3	fa279aaea8c8f5c6fc0fc942ac69274ced15c1d4	add-program-type-to-projects	registry	Add program type reference to projects	2026-12-31 15:12:03.14849+00	root	root@vm	2025-01-27 14:00:00+00	Claude	noreply@anthropic.com
b935f44f3eace95edc2fa318ed7de32c27e8ac1a	b93b975d490c4384a02a3f8a66a48d99fd35a84b	add-user-fields-for-family	registry	Add birth_date, user_type, grade fields to users	2026-12-31 15:12:03.181867+00	root	root@vm	2025-01-27 14:25:00+00	Claude	noreply@anthropic.com
7deaa9fb9f8f3d0309d635af087792c28525f78e	189953a84a37895f33e367d8eb0fe3b647a2bfdf	multi-child-data-model	registry	Add family_members table for multi-child support	2026-12-31 15:12:03.222383+00	root	root@vm	2025-01-27 14:30:00+00	Claude	noreply@anthropic.com
815c14422aeab29c0c21415ea7e8927785a1c910	36fd27b0aff2c634ec86eb7662a0ecbc11d188e6	payments	registry	Add payments infrastructure for Stripe integration	2026-12-31 15:12:03.254953+00	root	root@vm	2025-01-27 19:00:00+00	Claude	noreply@anthropic.com
eee70c0e408183c5d818fa1a6ce7e3b34d3b7cf6	344a280c4b37d460e57e312c538aa0507dae53e1	add-payment-to-enrollments	registry	Add payment_id reference to enrollments table	2026-12-31 15:12:03.283981+00	root	root@vm	2025-01-27 19:15:00+00	Claude	noreply@anthropic.com
acd808bf85b5a9d8971f598186ced619196ffd0e	8cdbcbf5f5d6b5933c1027b75293e23c21f82f45	notifications-and-preferences	registry	Add notifications and user preferences for attendance tracking	2026-12-31 15:12:03.318729+00	root	root@vm	2025-01-28 10:00:00+00	Claude	noreply@anthropic.com
5ce709b8eff5b3b920e7a675d78bee9dabd98367	9f6bfbd59ca138c524285ed7d9f0b7895354f801	parent-communication-system	registry	Add parent communication system with messages, recipients, and templates	2026-12-31 15:12:03.35451+00	root	root@vm	2025-01-28 11:00:00+00	Claude	noreply@anthropic.com
fbe73787977942423bb4d7ba5dd152c0c1551e38	fea7e5a85e605358de32808abb27b09f7dd78e83	performance-optimization	registry	Add database indexes and performance optimizations for production readiness	2026-12-31 15:12:03.402878+00	root	root@vm	2025-01-28 15:00:00+00	Claude	noreply@anthropic.com
d7d8aaecb2610865fd3801bb68ef57e474b29181	4a0067318476e1aa7150a0f54458884434cf9bfb	stripe-subscription-integration	registry	Add Stripe subscription integration for tenant billing	2026-12-31 15:12:03.438105+00	root	root@vm	2025-01-28 16:00:00+00	Claude	noreply@anthropic.com
8eb88eeec3cb411430882061df8d5563af64ba1c	3fa34c99f03fa41b55239b2a0c7f393ba3d49bbf	fix-multi-child-enrollments	registry	Fix multi-child enrollment constraints for cleaner architecture	2026-12-31 15:12:03.475243+00	root	root@vm	2025-07-15 00:34:24+00	Chris Prather	chris.prather@tamarou.com
4883848eccc158220c9e751882d20ae963d71f52	c4e3ea6ffbffc982060b0d165f60f0ff17bf78e7	flexible-enrollment-architecture	registry	Create flexible enrollment architecture supporting family, individual, group, and corporate students	2026-12-31 15:12:03.505742+00	root	root@vm	2025-07-15 01:09:59+00	Chris Prather	chris.prather@tamarou.com
f6dbddd094284b0b7296c6e8258922882ae24b5d	b5baa9d2cf71178ed6fd3382231eb69d0b310cfd	remove-student-id-foreign-key	registry	Remove student_id foreign key constraint to support polymorphic student references	2026-12-31 15:12:03.536856+00	root	root@vm	2025-07-15 01:28:59+00	Chris Prather	chris.prather@tamarou.com
ffe9a13ee38d1ffa2c706750718b34126adfe6e1	d2feca17971e5f93417b098a4295ff70ead570ee	fix-waitlist-family-member-refs	registry	Fix waitlist student_id to reference family_members instead of users	2026-12-31 15:12:03.563961+00	root	root@vm	2025-07-16 14:30:00+00	Claude	noreply@anthropic.com
3c3d83d65febc9de2fbce70f02fa01b5483736e8	49be975f75b20172863921261abf3906bc100990	fix-waitlist-reorder	registry	Fix waitlist position reordering to avoid unique constraint violations	2026-12-31 15:12:03.592718+00	root	root@vm	2025-07-16 12:30:00+00	Claude	noreply@anthropic.com
300e4d9f1d6bafe1b45f937ea482260f3313760d	b2b54846389dbdf3e2cf7ecbb15ae53fb4175d82	fix-waitlist-reorder-v2	registry	Improved waitlist position reordering to fully avoid constraint violations	2026-12-31 15:12:03.628861+00	root	root@vm	2025-07-16 22:50:00+00	Claude	noreply@anthropic.com
0903ffab54af2242711b1cb470a44753acf6c9d7	695f0a352ff02e4b5f84381856fe538ac1badbb7	fix-waitlist-reorder-v3	registry	Remove problematic database trigger and handle position reordering in application code	2026-12-31 15:12:03.664353+00	root	root@vm	2025-07-17 00:00:00+00	Claude	noreply@anthropic.com
acbd53f8d5ddfc205c3c1ca518ed92170803e32c	7b6df5319ffd75e81b5f3f06e95102a1df7f2e92	drop-transfer-business-rules	registry	Add drop and transfer business rules with admin approval workflow	2026-12-31 15:12:03.702127+00	root	root@vm	2025-09-18 00:00:00+00	Claude	noreply@anthropic.com
41ae5ed8ebd0150b8a8c2987bdbfd98967252b18	4ca09b1d82b01de2a829979849fa4a7f4c3120d4	remove-waitlist-position-constraint	registry	Remove unique constraint on waitlist position to allow status-based visibility	2026-12-31 15:12:03.728134+00	root	root@vm	2025-09-21 00:00:00+00	Claude	noreply@anthropic.com
788f8edbabafb05aef3b90f4b634beb1aaab7b8b	7dda1d870afb87ee03300b43bacf070e53c5c5ba	installment-payment-schedules	registry	Add payment schedules and scheduled payments for installment processing	2026-12-31 15:12:03.7545+00	root	root@vm	2025-09-23 03:35:05+00	Chris Prather	chris.prather@tamarou.com
2fc34cc17316d64ee48ef1c04e4d9c5e096b29ba	e7ea8e7d72a0222c7493190abb060dd0767adb28	simplify-installment-schema-for-stripe	registry	Simplify database schema to use Stripe native scheduling and retry features	2026-12-31 15:12:03.780546+00	root	root@vm	2025-09-24 18:00:00+00	Claude	noreply@anthropic.com
f61a99336db06d9d07bd30abcf6e18e98d7609ac	0f1e40107de5540b06f5181f72d75c6741728143	unified-pricing-infrastructure	registry	Add unified tenant-to-tenant pricing infrastructure	2026-12-31 15:12:03.829845+00	root	root@vm	2025-09-29 00:44:03+00	Chris Prather	chris.prather@tamarou.com
eb5973974d4f4c06b6e5a93c84b5a66bfcd8f342	031717d9b7ea0651ef6b5f67942c8c978f502dbe	consolidate-pricing-relationships	registry	Consolidate pricing relationships into unified model	2026-12-31 15:12:03.870969+00	root	root@vm	2025-09-29 16:07:15+00	Chris Prather	chris.prather@tamarou.com
20f187ed4e2e4c35404fcb5f7d48df933cebfcd5	6017815b229c39d2e9f7af54f1a963e3257a5bf2	pricing-relationship-events	registry	Add event sourcing for pricing relationship audit trail	2026-12-31 15:12:03.908905+00	root	root@vm	2025-09-29 19:55:59+00	Chris Prather	chris.prather@tamarou.com
5f3d84a4d2158ce0ffcfeabc5772970faca7c3d3	f41063facc70f0ff67e7cc54de594af5b99d358b	remove-pricing-plan-relationship-fields	registry	Remove obsolete target_tenant_id and offering_tenant_id from pricing_plans	2026-12-31 15:12:03.946507+00	root	root@vm	2025-09-29 22:27:51+00	Chris Prather	chris.prather@tamarou.com
a2248de7c1f81778ea19e6f9bc5c94e806e21268	5c6daf2fa1ab2205c6f0f0a0b153947e9304f3bd	passwordless-auth	registry	Passwordless auth: passkeys, magic links, API keys	2026-12-31 15:12:03.984075+00	root	root@vm	2026-03-25 00:00:00+00	Chris Prather	chris.prather@tamarou.com
afdf73989587e92e423e0b5f643361890a90a860	bdd207b58bea14042c69ffad9efcc71e3cbfbcd7	auth-notification-types	registry	Add auth notification types to notification_type enum	2026-12-31 15:12:04.008088+00	root	root@vm	2026-03-30 06:56:54+00	Chris Prather	chris.prather@tamarou.com
c0834addb5a970c41dc185be91f226cba562e013	314f27eca2ee77ce95e888776a12618b7d1bb0fc	tenant-domains	registry	Custom domain management for tenants	2026-12-31 15:12:04.033076+00	root	root@vm	2026-03-30 19:04:42+00	Chris Prather	chris.prather@tamarou.com
5656344b5447eb9e8d5b274f18d9fbfffa20f8d4	aeab9e685093de23275127520d1387c90bff2e78	magic-link-verification	registry	Add verified_at column for two-step magic link flow	2026-12-31 15:12:04.060894+00	root	root@vm	2026-03-31 12:11:05+00	Chris Prather	chris.prather@tamarou.com
c3c7ae6599f4db30315a79d7021519f29dafa31d	ca3c13270b018c747b12a06b702742a416a46a0e	waitlist-accepted-status	registry	Add accepted status to waitlist check constraint	2026-12-31 15:12:04.088593+00	root	root@vm	2026-04-05 01:37:21+00	Chris Prather	chris.prather@tamarou.com
b1024a8fd0df88c3fd8a543fb5a09512b3fa1cfb	a54ac0d95185ebb088b7bc391c48cb9cfbfb792e	seed-registry-storefront	registry	Seed registry tenant storefront (empty stub, deployed to production)	2026-12-31 15:12:04.119719+00	root	root@vm	2026-04-07 13:42:30+00	Chris Prather	chris.prather@tamarou.com
0d0c296e547099f9f75884c8283a0077920abc8c	a9ba1addc33ff4db697d5d08772d901f93ca4312	seed-registry-storefront-v2	registry	Seed registry tenant storefront with actual data	2026-12-31 15:12:04.159181+00	root	root@vm	2026-04-07 14:44:00+00	Chris Prather	chris.prather@tamarou.com
3c41efd35c15d993a9e2b9e7621c7f14de92649e	a27a8dd63d8941cf02199a86b6f9115998857b58	registry-landing-page-template	registry	Customize registry tenant landing page for Jordan's user journey	2026-12-31 15:12:04.187648+00	root	root@vm	2026-04-11 00:00:00+00	Chris Prather	chris.prather@tamarou.com
730dfd28d76922a358dc3e5eaeb144725df7111e	526f15f28e63d0a77f4806b4d3b7aa513564d281	fix-utf8-mojibake	registry	Delete DB templates with mojibake so app reimports fixed versions	2026-12-31 15:12:04.213712+00	root	root@vm	2026-04-11 12:00:00+00	Chris Prather	chris.prather@tamarou.com
4a34ed08664b5ae39f7caacd4f663285efb88267	819d7e62eb2165db006a8d41131c2cfaa0ab9f00	update-registry-landing-copy	registry	Update registry landing page copy and 3x2 card grid	2026-12-31 15:12:04.244099+00	root	root@vm	2026-04-11 14:00:00+00	Chris Prather	chris.prather@tamarou.com
44c65bead55e0a35c5372aa2410a7fe5b3bf0e6b	83f48bc9c421c0e1cf1f0825a2e6a9498ca63e0d	program-publish-status	registry	Add status to projects and contact_person_id to locations for admin program setup	2026-12-31 15:12:04.278575+00	root	root@vm	2026-04-19 00:00:00+00	Chris Prather	chris.prather@tamarou.com
c2d827c1542f2cf88b9769412919a1ee176147e7	3e1b6a2bee1de37a32150e01a522d5d6ed4caa09	enrollment-confirmation-notification-type	registry	Add enrollment_confirmation notification type	2026-12-31 15:12:04.300856+00	root	root@vm	2026-04-23 00:00:00+00	Chris Prather	chris.prather@tamarou.com
d8dd117aea69688b601f189b8a05f2cc9975b897	8c6355a7f1a9332e26a6d5cc6b845776838157c7	webhook-event-dedup	registry	Track processed Stripe webhook event IDs for deduplication	2026-12-31 15:12:04.329655+00	root	root@vm	2026-06-01 00:00:00+00	Chris Prather	chris.prather@tamarou.com
bfb052f4957649f0ccf5c59096ee321a100f2886	aa1d00cc663322063dd336e664e72e0f60d56910	enrollment-payment-dedup	registry	Unique index to make paid-enrollment finalization idempotent	2026-12-31 15:12:04.362987+00	root	root@vm	2026-06-01 01:00:00+00	Chris Prather	chris.prather@tamarou.com
e9ff0519934e4fcea62f4734c5b9d3b20c09ef4c	8951d1778d26f1f372e59ee27de44183a0470533	fix-attendance-student-id-fkey	registry	Remove student_id FK from attendance_records to allow polymorphic family_member references	2026-12-31 15:12:04.397297+00	root	root@vm	2026-06-08 00:00:00+00	Chris Prather	chris.prather@tamarou.com
3c299ff8324976d192be357e48699e64c975784f	5b0df8b63eb927e6f21cec635192008cda10414e	fix-clone-schema-identifier-quoting	registry	Quote dest_schema consistently with quote_ident in clone_schema to support reserved-word schema names	2026-12-31 15:12:04.436131+00	root	root@vm	2026-06-10 00:00:00+00	Chris Prather	chris.prather@tamarou.com
3207dcbdd391a3113f62367a901b0319137093bc	4aa621090f6b0cab6de2d09acb81779587e32827	tenant-stripe-connect	registry	Add per-tenant Stripe Connect account and readiness flags for destination charges	2026-12-31 15:12:04.465978+00	root	root@vm	2026-06-10 00:00:00+00	Chris Prather	chris.prather@tamarou.com
28e0bf2c6d92e23110f116d7ec4bd11d3a37c607	e1650770850473953cf5a6b823e1218eb79898a0	tenant-scoped-payments	registry	Move payment tables into tenant schemas and repoint enrollments.payment_id FK for tenant-local payment isolation	2026-12-31 15:12:04.508309+00	root	root@vm	2026-06-10 00:00:00+00	Chris Prather	chris.prather@tamarou.com
28d74506683168469a7f47f7ba0500804400ebeb	2f7b7598efa787ec0a430cca91477d7261b9414f	seed-free-platform-plan	registry	Seed platform-scope Free (0%) fallback plan	2026-12-31 15:12:04.531002+00	root	root@vm	2026-06-13 00:00:00+00	Chris Prather	chris.prather@tamarou.com
ab661862f6c5f4126610587fd3e7da46123c2f04	0660243596d8771fa9e2afcefbee446c73cf1cc6	create-default-pricing-relationships	registry	Create active platform relationships so tenant plans are selectable	2026-12-31 15:12:04.560532+00	root	root@vm	2026-06-13 00:00:00+00	Chris Prather	chris.prather@tamarou.com
a3a7d4de067885cf24f3b965cee829661b4e7c63	155381d51a2aa54184c5a14f38a58449f288d20c	tenant-platform-pricing-plan	registry	Add tenants.platform_pricing_plan_id FK and backfill existing tenants	2026-12-31 15:12:04.594221+00	root	root@vm	2026-06-16 00:00:00+00	Chris Prather	chris.prather@tamarou.com
4f5c0e1ad6352f2a79bd35ab6532bea463f381dc	742ee7a544d54b7c6d9052e7ffbf2fe7022b38dd	refund-application-fee-config	registry	Declare refund_application_fee on seeded platform + tenant plans	2026-12-31 15:12:04.620651+00	root	root@vm	2026-07-03 23:09:47+00	Chris Prather	chris.prather@tamarou.com
f2e5326eff1970535911be0d1222e035d521c000	82e0ce0ff7efe488352cae133cbe6d6f7725993d	suspend-rateless-tenant-plans	registry	Stop offering tenant plans with no resolvable revenue-share rate	2026-12-31 15:12:04.654462+00	root	root@vm	2026-08-03 23:18:43+00	Chris Prather	chris.prather@tamarou.com
0efcbdec112780d02871150d379f0e2b07264241	41842368d11c145c5430b6507668c56cb17014b7	pricing-plans-amount-cents	registry	Store pricing_plans money as integer cents; the rate lives only in pricing_configuration	2026-12-31 15:12:04.687247+00	root	root@vm	2026-08-06 00:00:00+00	Chris Prather	chris.prather@tamarou.com
d685f3eb74071b32ce295c7722ef57a33c66f5d5	bf42fde8d39cdadb38af50afa9b589bd1e036804	payments-amount-cents	registry	Store payments and payment_items money as integer cents	2026-12-31 15:12:04.73341+00	root	root@vm	2026-08-06 12:00:00+00	Chris Prather	chris.prather@tamarou.com
723b2c3e0164207d1f004b5584857c3f892cb0cc	0e5f13b006f2d71bff25eca81cecded06fe708b0	schedule-amounts-cents	registry	Store installment schedule money as integer cents	2026-12-31 15:12:04.768681+00	root	root@vm	2026-08-06 13:00:00+00	Chris Prather	chris.prather@tamarou.com
7299cb40a004b6904fadeecd2da45cb01f18da03	892f9c723523cda0a17dcb6f9fa3bfa143a12d87	refund-amounts-cents	registry	Store refund money as integer cents	2026-12-31 15:12:04.803483+00	root	root@vm	2026-08-06 14:00:00+00	Chris Prather	chris.prather@tamarou.com
1e944e76794f6455bcc241ac32a0cf7ad80786f0	483666918399420d0bbfee4a43e8deb77d5252f2	drop-installment-schedules	registry	Drop the installment schedule tables from registry and every tenant schema	2026-12-31 15:12:04.84596+00	root	root@vm	2026-08-13 13:50:16+00	Chris Prather	chris.prather@tamarou.com
124e93eb6de0fd73c5506f9d21d246c748f42f60	9591878e59201ab231ca064b0d779101c4a73e91	retire-registry-plus-plan	registry	Stop offering the seeded Registry Plus hybrid plan	2026-12-31 15:12:04.882044+00	root	root@vm	2026-08-13 14:37:13+00	Chris Prather	chris.prather@tamarou.com
51493d6426abe6800146664a09dd14c4845ef24c	4fabd2002bc65abf6f175b4f55da593797e00fb6	webhook-events-processed-at	registry	Add processed_at to registry.webhook_events for received-to-processed latency	2026-12-31 15:12:04.912972+00	root	root@vm	2026-08-15 14:37:28+00	Chris Prather	chris.prather@tamarou.com
38dbe5f9ef7655079f93ab63a547b6ae7ea6c022	a6066943256c26ecb505ae52cc54919030e8534d	payments-typed-obligation	registry	Typed columns for the capacity-refund obligation, and a CHECK on payments.status	2026-12-31 15:12:04.96495+00	root	root@vm	2026-08-22 23:30:00+00	Chris Prather	chris.prather@tamarou.com
cd225459045762634487962815fd105ace1caf30	d693d33b9dab7f8231ffe47cb365268b54d159ef	enrollment-reenrol-after-drop	registry	A cancelled enrollment stops occupying its seat, so a dropped child can re-join	2026-12-31 15:12:05.011769+00	root	root@vm	2026-08-26 22:00:00+00	Chris Prather	chris.prather@tamarou.com
4f4968a7059d18a3163416e0754cd69981058282	9924e24152ed3c4b860e21f4cadb23f5d91d8e35	set-launch-revenue-share-rate	registry	Move the offered revenue-share plan to the launch rate and mark it as the launch plan	2026-12-31 15:12:05.05101+00	root	root@vm	2026-09-04 14:50:00+00	Chris Prather	chris.prather@tamarou.com
49f1934e333630282a31ceaf6eeb71898b27d9c5	e6fb13e011417f470d6d4ee424ba9bfb6ddf0fa5	seed-tier-pricing-options	registry	Put the Solo/Studio/Empire tier model into the plans the signup page renders	2026-12-31 15:12:05.088304+00	root	root@vm	2026-09-04 16:05:00+00	Chris Prather	chris.prather@tamarou.com
0f7d16835c8b41ad227ab66d68c36003de68fc21	19f7d9dbbb4d29ecfc81ee77d521b8b57f801d5f	clear-template-import-stamps	registry	Drop stamps computed from bytes so the fixed character-based import re-stamps every row	2026-12-31 15:12:05.133334+00	root	root@vm	2026-09-13 21:15:00+00	Chris Prather	chris.prather@tamarou.com
20680f8b72d460b535289c226047d46b15a1a499	168162a565c0683a207bd496b7098582d120d22b	tenant-slug-lowercase	registry	Tenant slugs must be lowercase: clone_schema case-folds an unquoted dest_schema	2026-12-31 15:12:05.175232+00	root	root@vm	2026-09-14 04:05:00+00	Chris Prather	chris.prather@tamarou.com
a7040f956947ab1eaa9b1eb52dac77c768d24082	b954ff9b2c773c4b94766e46b4c7867c62fb2ab6	session-waitlist-toggle	registry	A session can turn its waitlist off, so a full one is simply full	2026-12-31 15:12:05.22728+00	root	root@vm	2026-09-24 12:10:00+00	Chris Prather	chris.prather@tamarou.com
2a46bba61658475c68afeeaf8a8333220197df38	e12fab7b39c35cd9c3740e9e177858d2412a0632	pricing-plan-versions	registry	Pricing plans become append-only versions, and a charge records the version it used	2026-12-31 15:12:05.29185+00	root	root@vm	2026-09-26 19:20:00+00	Chris Prather	chris.prather@tamarou.com
e5488490cd4c51eeff34b23533b1a576214ba3dc	7e188e2af6ae740b521a797f7c9874fb12c957d1	user-deactivation	registry	A departed staff member can be deactivated, which revokes every way in	2026-12-31 15:12:05.334571+00	root	root@vm	2026-09-27 15:30:00+00	Chris Prather	chris.prather@tamarou.com
3b44ac15d9b45f35b00f7fdcb7bc0455f131f2de	2545a59d5d8631265f410068732e1784bf5e5003	tenant-signup-drop-plan-page	registry	Signup stops asking which plan: everyone starts on the one tier that is on sale	2026-12-31 15:12:05.366726+00	root	root@vm	2026-09-28 17:45:00+00	Chris Prather	chris.prather@tamarou.com
5f054736a12b03dd860447d9c5aa4354124fa7fc	b2d61546b298825409fb563ca6703acefcd64f4f	tenant-created-from-ip	registry	Record which address provisioned a tenant, so the clone cost can be bounded	2026-12-31 15:12:05.41353+00	root	root@vm	2026-09-28 23:20:00+00	Chris Prather	chris.prather@tamarou.com
a985ade9d594ea8f7f23d090f87782247ab35b1a	8ffa4bff43425fec72bd6fd38d6bb70425b89f1b	instalments-declared-in-configuration	registry	An instalment offer becomes a declared shape rather than a boolean and a count	2026-12-31 15:12:05.450058+00	root	root@vm	2026-09-29 17:55:00+00	Chris Prather	chris.prather@tamarou.com
8b18333bb7b02f9e0b7b8bd9a06119c2bdae7f29	3e2c7d9745770f77757b455a88ec99c4e9f60b96	payments-carry-instalments	registry	A payment can be one instalment of several, recorded at enrolment rather than derived from Stripe	2026-12-31 15:12:05.496338+00	root	root@vm	2026-09-29 19:40:00+00	Chris Prather	chris.prather@tamarou.com
482b7ffee557fb56a318a238cad5bfa863c3ebd3	029ad6f760c9a2dca55b55da29fab103fe7f480c	platform-settings	registry	Platform configuration Alex can see and change without a deploy	2026-12-31 15:12:05.545359+00	root	root@vm	2026-09-30 15:45:00+00	Chris Prather	chris.prather@tamarou.com
0b109058cb119603bba20014e1c322f8cdbb41bd	930660ff8c37f61d4cfb9513c59fe7b37c799105	magic-link-expiry-one-hour	registry	A magic link lasts an hour rather than a day	2026-12-31 15:12:05.58791+00	root	root@vm	2026-10-03 00:30:00+00	Chris Prather	chris.prather@tamarou.com
9226348ab8a8de0a5d645aab5a60e085d9e5603e	46f6591370f3bd1deae323a9aaf2513921692bbf	payments-record-platform-fee	registry	Record what the platform took on a charge, and the plan version it took it under	2026-12-31 15:12:05.634594+00	root	root@vm	2026-10-05 18:00:00+00	Chris Prather	chris.prather@tamarou.com
36339a19600bb0603d8b549e379a84d2f4c31770	55639760aae3dd8c687dc961cf161b3a5ff87ae3	waitlist-joined-notification-type	registry	A parent who joins a waitlist gets it in writing	2026-12-31 15:12:05.665018+00	root	root@vm	2026-10-08 17:30:00+00	Chris Prather	chris.prather@tamarou.com
4b26e805ef3f76017e8e2f48bb26f096032c5544	e7cfdc953acc75ede33464c31ca4967fd09beca8	domain-notification-types	registry	A tenant hears the outcome of domain verification	2026-12-31 15:12:05.695662+00	root	root@vm	2026-10-10 14:00:00+00	Chris Prather	chris.prather@tamarou.com
003b7c0f8200f5fd1ec223e09741654ae9662a4a	cd5862a2e613bd8cc84ad4f5c2d2fda728dbdb7b	send-cap-setting	registry	The unverified-tenant send cap is a row Alex can change	2026-12-31 15:12:05.727072+00	root	root@vm	2026-10-10 19:30:00+00	Chris Prather	chris.prather@tamarou.com
9d8ffe01420a63c9d947f43cfd750757da3dcb62	aaa8a557ca4a97aa840cbef573d5f49c592af200	workflow-step-label	registry	A workflow step has a name a person can read, beside the note for developers	2026-12-31 15:12:05.76589+00	root	root@vm	2026-10-13 16:10:00+00	Chris Prather	chris.prather@tamarou.com
61e86b5860902410a8a28e1a212b299689d11a00	85cbc4fff6fea29cf38f30c7041578952dbb3f19	collapse-platform-tenant	registry	The platform is one tenant row: the all-zeros row, slug registry	2026-12-31 15:12:05.808326+00	root	root@vm	2026-11-23 12:00:00+00	Chris Prather	chris.prather@tamarou.com
f4e3c4f22d425732fcbe9751b2cc4f11b83c9b0a	f99fe69ed6827e388fe5b7aaf6812c5dd8770051	tenant-users-role	registry	A membership carries its own role, so authority is read per tenant	2026-12-31 15:12:05.859033+00	root	root@vm	2026-11-23 18:00:00+00	Chris Prather	chris.prather@tamarou.com
b6a2f0778c5f1b8c4f45841129ee9a2d52a1e91a	13f95cc3fda3cbb7fe88c72ede391fbe03250b13	platform-tenant-unlinks-solo	registry	The platform takes no share of its own sales	2026-12-31 15:12:05.895551+00	root	root@vm	2026-11-23 20:00:00+00	Chris Prather	chris.prather@tamarou.com
ca6fec4debbcbf8af172ae04d882036c4b0d132a	f2db380186128185c26aba247c34995675e9a06b	operator-right	registry	The platform tenant holds the operator right as seeded data	2026-12-31 15:12:05.92703+00	root	root@vm	2026-11-23 22:00:00+00	Chris Prather	chris.prather@tamarou.com
98439380cc75400ca65bc48ee27e7f19a20981df	d4aa7bb524027066e63c138be712ae081d03ddcc	waitlist-offer-notification-types	registry	A parent who opted in hears about a waitlist offer and its expiry	2026-12-31 15:12:05.951451+00	root	root@vm	2026-11-23 23:00:00+00	Chris Prather	chris.prather@tamarou.com
bea3ff7c2f9ee2383a93a41094664bc77bc8e1d7	4ebbed270385b6930ffe021dea847db44faee19a	tenant-stripe-account-unique	registry	A Stripe account id belongs to one tenant at most	2026-12-31 15:12:05.983252+00	root	root@vm	2026-11-24 00:00:00+00	Chris Prather	chris.prather@tamarou.com
e8b8d42aaf2238ce300b9a8934a881ddf24eeeb1	e9ce1ca6bd4e067f173f9f53ae11277165683fcc	webhook-events-connect-payload	registry	Store refund, dispute and customer events from the Connect endpoint for later	2026-12-31 15:12:06.011647+00	root	root@vm	2026-11-24 01:00:00+00	Chris Prather	chris.prather@tamarou.com
a672b8f94e5d63882b800757856c05f9cd461fec	d280fdb7ca1ff91940044af5d86ace0afa4365fd	pricing-plan-rate-check	registry	A plan rate written in SQL is held to the rule PricingPlan->create enforces	2026-12-31 15:12:06.041585+00	root	root@vm	2026-11-24 02:00:00+00	Chris Prather	chris.prather@tamarou.com
47c63377bec3e8cbec9e1027d6b00ebefef03401	539f4b536695d7b1581ccf03e38edf7555f2a2b1	payments-platform-fee-refunded	registry	Record how much of the platform fee Stripe reports refunded	2026-12-31 15:12:06.07693+00	root	root@vm	2026-11-24 03:00:00+00	Chris Prather	chris.prather@tamarou.com
25b283927f9405f30b299027f21e58d81f242400	4ed1ab2db923466ed037b6c191900c04ce004481	tenant-plan-has-rate	registry	A tenant links only to a platform plan that carries a rate	2026-12-31 15:12:06.116921+00	root	root@vm	2026-11-24 03:30:00+00	Chris Prather	chris.prather@tamarou.com
b1afd3dadcbc64642cf1280bb90f683e3aa7e214	48f2a066ad267f31d37f8593d53d5f0864e6aa70	priceops-offer-versions	registry	Resources and offers with append-only versions, immutable once published	2026-12-31 15:12:06.1643+00	root	root@vm	2026-11-24 04:00:00+00	Chris Prather	chris.prather@tamarou.com
4693a092868c7a89538d03a8d72be9ba8a383922	28d0adf04ef910d1cdc6abf8083181fbef400e6e	priceops-offer-policies	registry	Offer versions carry price, units, payment plans, policies and conditions as data	2026-12-31 15:12:06.204071+00	root	root@vm	2026-11-24 05:00:00+00	Chris Prather	chris.prather@tamarou.com
9c29b9f3efcea6df803676964f375f39e1b2f9cb	43566c99de5d7df5d97a6558bea739c682b178ff	priceops-entitlements	registry	Entitlements record holder, payer, stamped offer version and plan, and in-effect period	2026-12-31 15:12:06.242692+00	root	root@vm	2026-11-24 06:00:00+00	Chris Prather	chris.prather@tamarou.com
44af8b065e0e4213dd2658b391307be392b6330a	d19fe4d7e1b5d37a251331a14cf825e440c4aa34	priceops-entitlement-one-phase	registry	One schedule phase of an offer in effect at a time per holder, by exclusion constraint	2026-12-31 15:12:06.317579+00	root	root@vm	2026-11-24 07:00:00+00	Chris Prather	chris.prather@tamarou.com
7aa55c6bc7e28c6e05f161d2c4b9a0297c54b97c	0562fc15b4a8d89398b694896b02e32c65e46400	priceops-entitlement-units	registry	A discrete entitlement holds named units of a finite resource, never past its capacity	2026-12-31 15:12:06.357711+00	root	root@vm	2026-11-24 07:30:00+00	Chris Prather	chris.prather@tamarou.com
f9f623bf03447c600f457a7eda26623fe0261165	87b255a8222a7df0f7ca81c80dfc7e5d99d6ac31	priceops-entitlement-lifecycle	registry	An entitlement is active or ended once, with when and why, and links to the payment that created it	2026-12-31 15:12:06.391616+00	root	root@vm	2026-11-24 08:00:00+00	Chris Prather	chris.prather@tamarou.com
f4bafd47b218c3ced235d8f4d268ac6f97e74a11	97070b035912d8bc25a735aafd92e8388fd8d92e	bootstrap-platform-offers	registry	The bootstrap seeds Solo v1 and the platform's offers to itself, with registry's entitlements	2026-12-31 15:12:06.442832+00	root	root@vm	2026-11-24 08:30:00+00	Chris Prather	chris.prather@tamarou.com
c10baef3750b3cb270c857057a98d09391b041a9	93afac3f5042c053cd653895626aee96373d3f87	priceops-occurrence-resources	registry	An occurrence is its own finite resource, and a class offer covers its class's occurrences	2026-12-31 15:12:06.485681+00	root	root@vm	2026-11-24 09:00:00+00	Chris Prather	chris.prather@tamarou.com
bc3408ec460bb93f449568284cc0d84a5f9e9ab5	25f732f2e408a21f93ffc8ada5fcfbd26bef4546	operator-right-entitlement	registry	The platform holds the operator right as an entitlement, and the interim table goes	2026-12-31 15:12:06.523009+00	root	root@vm	2026-11-24 09:30:00+00	Chris Prather	chris.prather@tamarou.com
c12f623ddfbb54d4c55ae4ec2866f0df51b710ca	ec3a93940f3905d600f569a5f411fa36cdaffbb1	self-offer-guard	registry	Only the platform tenant may hold the platform's offers to itself (holder_is_offerer)	2026-12-31 15:12:06.555014+00	root	root@vm	2026-11-24 10:00:00+00	Chris Prather	chris.prather@tamarou.com
4b0a66a2145016179573b21f17579912018052d5	ac2ddc88c594ff8397c9bb54f5f0bd5d99e6e4a7	platform-entitlement-one-in-effect	registry	A tenant holds one active platform entitlement to payment processing at a time	2026-12-31 15:12:06.588282+00	root	root@vm	2026-11-24 11:00:00+00	Chris Prather	chris.prather@tamarou.com
53fbbe230350dec54c28791a4e837b9f7cd8f792	3fa4ee189b121258e1071b6c452f4a50a746c97f	platform-entitlement-replaces-plan-link	registry	A tenant's platform fee comes from its platform entitlement, and the plan link is dropped	2026-12-31 15:12:06.638785+00	root	root@vm	2026-11-24 12:00:00+00	Chris Prather	chris.prather@tamarou.com
c64592d9d2dde57f3eec4c6ebbb3659cb063743b	73ed775c6952803f21bd0e90ca674c53ecbc852e	offer-publishing-adds-percentage-of-sales	registry	offer-publishing gains a percentage-of-sales payment step; the stored workflow is cleared so import rebuilds it	2026-12-31 15:12:06.67044+00	root	root@vm	2026-11-24 13:00:00+00	Chris Prather	chris.prather@tamarou.com
f0a4f55ba657aa26ca574bf9ba40872cf441059f	7be578d022b2680319b6dff005a9309fe8e2fd38	offer-publishing-adds-use-policy	registry	offer-publishing asks for a use policy, so the stored workflow is rebuilt from YAML	2026-12-31 15:12:06.695572+00	root	root@vm	2026-11-24 14:00:00+00	Chris Prather	chris.prather@tamarou.com
62388102bfbedfdd7640f8b026241a36b5f57ab5	ef6dffd671ef5d85e91a5dd4259d9667ef2a72b5	offer-publishing-adds-resource-step	registry	offer-publishing starts at a resource step, so the stored workflow is cleared for re-import	2026-12-31 15:12:06.726262+00	root	root@vm	2026-11-24 15:00:00+00	Chris Prather	chris.prather@tamarou.com
73a3d860a6912b73de7c53a9a01b84d88cb98c6f	831d2b69052857ade91c808b407eb3db9c5afa48	offer-publishing-adds-refund-policy	registry	offer-publishing asks for a refund policy at its own step, so the stored workflow is rebuilt from YAML	2026-12-31 15:12:06.751434+00	root	root@vm	2026-11-24 16:00:00+00	Chris Prather	chris.prather@tamarou.com
d8a9b842a07bd75be465900ed0d5bb00f05a2fde	5facc90472dbed22d12feb3da1ec2de9e9ac1f5a	offer-publishing-adds-change-policy	registry	offer-publishing asks for a change policy, so the stored workflow is rebuilt from YAML	2026-12-31 15:12:06.782734+00	root	root@vm	2026-11-24 17:00:00+00	Chris Prather	chris.prather@tamarou.com
48de20285d571433867e32335386b105696fba0e	44836d16a17f8cb536ef01cbb1514525de84925f	offer-publishing-adds-expiry-policy	registry	offer-publishing asks for an expiry policy, so the stored workflow is rebuilt from YAML	2026-12-31 15:12:06.813815+00	root	root@vm	2026-11-24 18:00:00+00	Chris Prather	chris.prather@tamarou.com
49a28efbfc9b2d28e6e167b3c4e60a7d416badfc	59d47cc63b7cfc5bc281a448ba82ccd20f63382e	platform-offer-to-tenants-guard	registry	Registry always keeps a current platform offer to tenants, checked at commit	2026-12-31 15:12:06.842856+00	root	root@vm	2026-11-24 19:00:00+00	Chris Prather	chris.prather@tamarou.com
cd855e623cbb9cf7e60b1c5d2e3d6a15a6e5d864	c7bb07b1f2e58d38a459fe582116c8fa52d2a634	platform-offer-resource-keeps-name	registry	The resource a current platform offer to tenants is for keeps its name	2026-12-31 15:12:06.869324+00	root	root@vm	2026-11-24 20:00:00+00	Chris Prather	chris.prather@tamarou.com
8ad790e56f462911d4768cd91c094d64343c1e8e	68eead1eea4aec23b85012fe077f038f507a10df	payments-offer-version-stamp	registry	A payment is stamped with the offer version it was sold under, fixed once set	2026-12-31 15:12:06.899326+00	root	root@vm	2026-11-24 21:00:00+00	Chris Prather	chris.prather@tamarou.com
abddbe52ed4533f4efc0bb4423aec799763ee573	69eda6e95dda347a1ac7926a6033e55b3ace6e88	drop-pricing-relationships	registry	Drop pricing_relationships, its event log and view, and billing_periods from registry and every tenant schema	2026-12-31 15:12:06.932764+00	root	root@vm	2026-11-24 22:00:00+00	Chris Prather	chris.prather@tamarou.com
9ec6474834d9d6fc8e43ac0f336626e4d837c222	9a06ed3eebb4b2270311c286594ea196e2449352	remove-free-platform-plan	registry	The platform Free plan goes: absence is not zero, so no tenant falls back to 0%	2026-12-31 15:12:06.966319+00	root	root@vm	2026-11-24 23:00:00+00	Chris Prather	chris.prather@tamarou.com
4c1f74488040d08e3d9e72887d056cd5ab60c65f	52936d899c8687e8d8cefe37b1cf7650ffd317e3	entitlement-uses	registry	Marking attendance records one use of the entitlement held for that occurrence, with who and when	2026-12-31 15:12:07.003896+00	root	root@vm	2026-11-25 00:00:00+00	Chris Prather	chris.prather@tamarou.com
7f159e1fb1795c0da3731556dc2c8c4ffe5d4f33	346477fe99aa97d9374e2815a38cfe2839badf4b	holds-placed-at	registry	A hold records when it was placed, so a charge can extend it by its own length	2026-12-31 15:12:07.034629+00	root	root@vm	2026-11-25 01:00:00+00	Chris Prather	chris.prather@tamarou.com
f0fed98016186cb02bfc0481f9e5360d9c621332	8d1f45ccaaa4af8387ef3296c0a7ee17e3564bac	entitlement-refunds-per-entitlement	registry	A Stripe refund is recorded once per entitlement, so one refund can be shared among a payment's entitlements	2026-12-31 15:12:07.068171+00	root	root@vm	2026-11-25 02:00:00+00	Chris Prather	chris.prather@tamarou.com
2860defe903d61948ef856ce7a5bdd386dcdbda0	dafe754b7e8c5578e3dd04b07b009a19038e3846	retire-unpublished-platform-plans	registry	Studio, Empire, Registry Plus and Standard stop being platform plans: Solo is the one offer	2026-12-31 15:12:07.107352+00	root	root@vm	2026-11-25 03:00:00+00	Chris Prather	chris.prather@tamarou.com
c210cfe77ab168e5efbd5bcd0dcff7bf4d2bc4a6	dc598d32b828082ce7b277405771d558fa77bcf7	holds-lifetime	registry	A hold records its placed lifetime, so a charge extends it once and never past twice that	2026-12-31 15:12:07.137384+00	root	root@vm	2026-11-25 04:00:00+00	Chris Prather	chris.prather@tamarou.com
140a3f0a370b0c376d380c3f46afbb1443facee7	abc7e6ddeb6433ba1f666ff9cbe3d5405703e734	retire-launch-rate-marker	registry	No metadata marker names the plan the platform sells: the quote reads its current published Solo version	2026-12-31 15:12:07.16471+00	root	root@vm	2026-11-25 05:00:00+00	Chris Prather	chris.prather@tamarou.com
fea14fe6fc7f251f8bdf86a66fb4345a7b7fbbbf	b9c8292410a8a9fd960b84d8cb28f4b9907e6e5a	entitlement-stripe-move-adds-dispute-step	registry	entitlement-stripe-move gains its apply-dispute step: the stored workflow is cleared so import rebuilds it	2026-12-31 15:12:07.189686+00	root	root@vm	2026-11-25 06:00:00+00	Chris Prather	chris.prather@tamarou.com
67fc57895824976451550fb437a642ca0f07a778	29c74ab638f73bba9ba5d09087ec2480a59e14b9	drop-tenant-billing-columns	registry	The platform no longer bills tenants by subscription, so the tenants billing columns go	2026-12-31 15:12:07.225114+00	root	root@vm	2026-11-25 07:00:00+00	Chris Prather	chris.prather@tamarou.com
ad67f3eca9776f5999c39c65df263fdbf4724adb	ab57ad3b565d60ff60c97844eaf8e9ee2af15fa6	workflow-roles-data	registry	Who may run a workflow is stored on its row as roles or the public mark, in registry and every tenant schema	2026-12-31 15:12:07.26223+00	root	root@vm	2026-11-25 08:00:00+00	Chris Prather	chris.prather@tamarou.com
dbbc9c8c85556862d3742c17b98211058384d8d9	0b3c0c6c14e9d1933bc33483308f6f467140803b	attendance-check-drops-schedule-next	registry	The attendance check queues its own next run, so the no-op schedule-next step leaves every stored attendance-check workflow	2026-12-31 15:12:07.295813+00	root	root@vm	2026-11-25 09:00:00+00	Chris Prather	chris.prather@tamarou.com
ad814aaf80548100a79610c9aa3d848555116901	6e51a63098e63560ec5851b55b8f27c3f3527928	offer-version-resource-set	registry	An offer version may buy a set of resources, frozen at publish, in registry and every tenant schema	2026-12-31 15:12:07.335467+00	root	root@vm	2026-11-25 10:00:00+00	Chris Prather	chris.prather@tamarou.com
ac0e104c608ea826e424a905464b7fb7bbf5f66a	c5898408667f251e1915d2a39d43cc2496169d88	workflow-run-entitlements	registry	The right to run a workflow is an entitlement from registry: registry holds one per workflow; one in effect per holder and workflow	2026-12-31 15:12:07.371568+00	root	root@vm	2026-11-25 11:00:00+00	Chris Prather	chris.prather@tamarou.com
c4577f9ed002d22ef252cde75c41fef3d61212e0	b7f97ac13671c7e62ca35dc65021163d2ffba34a	location-time-zone	registry	Each location records its IANA time zone, so an occurrence reads its local start and date there	2026-12-31 15:12:07.424971+00	root	root@vm	2026-11-25 12:00:00+00	Chris Prather	chris.prather@tamarou.com
555dfe51268290f1d67b6a9afd2bc657dc3a6e48	4538fc31832fc331ac4b0c497f0df371c47f46a9	entitlement-terms-version	registry	Each entitlement records the /terms version its booker agreed to, set only at insert, in registry and every tenant schema	2026-12-31 15:12:07.461004+00	root	root@vm	2026-11-25 13:00:00+00	Chris Prather	chris.prather@tamarou.com
d37b390cab22dfc0184121debf99110ed1c70e53	46f6c748e681b6645aa59124b8392ef28da56c5f	solo-grants-workflow-set	registry	Solo v2 supersedes the unheld v1 on its terms; its stored set grants payment processing and every shipped workflow's run right	2026-12-31 15:12:07.506036+00	root	root@vm	2026-11-26 00:00:00+00	Chris Prather	chris.prather@tamarou.com
e457e55538adbe6fca95c5612401000fa7b33f50	54770d29fbfc29aed4349a332f77cc440d8fc5dd	registry-run-right-at-import	registry	registry holds the run right to each workflow imported into it, at import, and to any imported since workflow-run-entitlements	2026-12-31 15:12:07.533066+00	root	root@vm	2026-11-26 12:00:00+00	Chris Prather	chris.prather@tamarou.com
7ff2f2f6f557429c874e03b97ba70a6832c0d2f0	af31bb80700a3bd59f6a4d1a77ddb68d2102bff1	template-editor-admin-only	registry	Every stored template-editor workflow is admin only, as its YAML declares: saved template text runs as Perl on the server	2026-12-31 15:12:07.55949+00	root	root@vm	2026-11-26 22:00:00+00	Chris Prather	chris.prather@tamarou.com
f6d351ef0625ac816b0c5c8af9e8c114f47a8a80	7e43d10972d76cc92ca37b75ee283625a2fa4370	solo-grants-session-workflows	registry	Solo v3 lists v2's set plus the four session workflows' run rights; each active v2 holder moves onto it on identical terms	2026-12-31 15:12:07.600044+00	root	root@vm	2026-11-27 12:00:00+00	Chris Prather	chris.prather@tamarou.com
3a2b3f6f7c975fad6bd6ebf6cf6f1a29d9126bf3	509950b70ff8610490918c81b038e3425d14d9bd	session-resources	registry	A session is one finite resource whose days are its events; a finite resource may keep a queue waitlist, in registry and every tenant schema	2026-12-31 15:12:07.630922+00	root	root@vm	2026-11-27 12:00:00+00	Chris Prather	chris.prather@tamarou.com
1fc697a1697ca1691fd16713ed3f44f3c69bdb7d	a9b4648172c147c5ec0dc05db69cc459ccbe52d4	priceops-session-vocabulary	registry	Offer versions declare approval, change targets and price difference, make-ups, missed payment, and the sibling (offer_ids?) and early-bird conditions; the singular sibling shape is retired	2026-12-31 15:12:07.666827+00	root	root@vm	2026-11-27 12:00:00+00	Chris Prather	chris.prather@tamarou.com
ef54a8998315efad90d1d17e28655804ae89c02d	3a18efede6ad9ed0619b4e4ab6bf6ab10d9b577f	entitlement-past-due-and-transfer	registry	An entitlement can be past due (a flag), end unpaid or transferred, link the one it was transferred from; payments name their entitlement	2026-12-31 15:12:07.704572+00	root	root@vm	2026-11-27 13:00:00+00	Chris Prather	chris.prather@tamarou.com
92b24fc832c751c3e379f8f5ee39b197ef0e003a	67ec7c686054cfaaf4c9ea71c7d668071cecd7c5	entitlement-uses-per-day	registry	A use is a present or absent mark of one day, an occurrence's event or a session's day, in registry and every tenant schema; an absence may link its make-up credit	2026-12-31 15:12:07.735266+00	root	root@vm	2026-11-27 14:00:00+00	Chris Prather	chris.prather@tamarou.com
f1efe1aba6ecc1aeceff4dd1c3d00a01390fe10a	ca3dc8348e6dadf7119715c2de995e1f771d7cac	waitlist-entries	registry	A session resource's waitlist is a first-come queue of children, in registry and every tenant schema	2026-12-31 15:12:07.771448+00	root	root@vm	2026-11-27 15:00:00+00	Chris Prather	chris.prather@tamarou.com
289d691cfe2233b10e76ddb5da8855573e65716a	df857c54706b692209173995a3b36692e599f7d9	instalment-payment-plans	registry	Instalments are a payment plan kind (count, cadence, optional surcharge); a version offering them is published only with a missed_payment policy, in registry and every tenant schema	2026-12-31 15:12:07.808609+00	root	root@vm	2026-11-27 16:00:00+00	Chris Prather	chris.prather@tamarou.com
4bacd8baf5a866d87fc5edf3508822d0803d7b8b	8e7fb12d85ee6aee57be4ba63c69f45a4c2aad59	entitlement-requests	registry	A refund or change whose policy needs approval is a request an admin decides once, in registry and every tenant schema	2026-12-31 15:12:07.860967+00	root	root@vm	2026-11-27 17:00:00+00	Chris Prather	chris.prather@tamarou.com
11e424ad0d774c0125663cc2fce23c808ce35330	3c969dd236e5b498057bda5e44b37bc582333230	parallel-session-days	registry	Two sessions of one program may share a location and start: session days are unique per session and instant, other events per program, location and time, in registry and every tenant schema	2026-12-31 15:12:07.903501+00	root	root@vm	2026-11-27 17:30:00+00	Chris Prather	chris.prather@tamarou.com
8e9e120f4debf9b877d91a67333f4ef3cb1d0c8c	7f4274e4c0eb794fde6543748e4996164584c1fc	offer-publishing-asks-approval	registry	offer-publishing and in-studio-class-setup ask for approval, change targets, price difference and make-ups; registry's stored copies are cleared so import rebuilds them	2026-12-31 15:12:07.941954+00	root	root@vm	2026-11-27 18:00:00+00	Chris Prather	chris.prather@tamarou.com
952cbce5312b577296dd089916345a46f0931db9	0e11662b1879415a13c53111bf3ff63dc4c19057	payments-status-adds-cancelled	registry	A payment can be cancelled: an instalment row nothing will bill once its schedule is cancelled, in registry and every tenant schema	2026-12-31 15:12:07.980638+00	root	root@vm	2026-11-28 12:00:00+00	Chris Prather	chris.prather@tamarou.com
e79111c004df75507ff3bed5723c92c2c8671c34	975d58e03090b2130d0d285c258a6a69bdf823cf	entitlement-change-adds-destination	registry	A change picks its destination in its own step: the stored entitlement-change workflow is cleared so import rebuilds it, in registry only	2026-12-31 15:12:08.017745+00	root	root@vm	2026-11-29 12:00:00+00	Chris Prather	chris.prather@tamarou.com
97e97bc5542edc8e579815ba2484a8f846dba134	868ccee7babf3f7380061f969983b4f1758680b1	entitlement-refunds-name-their-payment	registry	A refund recorded against an entitlement names the payment it returned money on, in registry and every tenant schema	2026-12-31 15:12:08.050725+00	root	root@vm	2026-11-30 12:00:00+00	Chris Prather	chris.prather@tamarou.com
4c8036a9097644286bc68e1f959b9c8c728a37fd	e44454f205e40917a81e7959fa1d023502d9f7ab	entitlement-change-adds-decide	registry	A change decides its price difference in its own step: the stored entitlement-change workflow is cleared so import rebuilds it, in registry only	2026-12-31 15:12:08.077631+00	root	root@vm	2026-11-30 13:00:00+00	Chris Prather	chris.prather@tamarou.com
de5b5e62828dee6a159079ae35348ad77499b948	965f66212813d4e527f95268d1f1babe9b33d9c0	entitlement-refund-adds-approval	registry	A refund whose policy needs approval waits for an admin: the stored entitlement-refund workflow is cleared so import rebuilds it, in registry only	2026-12-31 15:12:08.105856+00	root	root@vm	2026-11-30 13:00:00+00	Chris Prather	chris.prather@tamarou.com
d6d73ab91539a193b53ded6e0bf0d2dc9c713f35	17ec5d13ae99048de8c08fc25b79229334d66df2	entitlement-requests-adds-moot	registry	A request whose booking ended or whose run finished before an admin decided becomes moot, in registry and every tenant schema	2026-12-31 15:12:08.14162+00	root	root@vm	2026-11-30 14:00:00+00	Chris Prather	chris.prather@tamarou.com
056653080f1b04181cdfee3fa655deeff7ad3169	b01b8db0a30c3b60381e283a932e4e045c388a94	entitlement-change-adds-approval	registry	A change whose policy needs approval waits for an admin: the stored entitlement-change workflow is cleared so import rebuilds it, in registry only	2026-12-31 15:12:08.171213+00	root	root@vm	2026-11-30 15:00:00+00	Chris Prather	chris.prather@tamarou.com
c60d49da268b19878952e993d87a8d1991c85787	c2fdf9fdd59f9b1128f481e975c90579e7398b5b	waitlist-offer-lapse-notification-types	registry	The queue's offer and its lapse are their own notification types, apart from the old model's	2026-12-31 15:12:08.19849+00	root	root@vm	2026-12-03 19:00:00+00	Chris Prather	chris.prather@tamarou.com
d06db825aac19d0762b5f6e9eff73d309b754e26	ad4b4e06f60e5f7074aaea4a2f421d908095e640	entitlement-uses-credit-only-absent	registry	Only an absence may name the make-up credit it earned, in registry and every tenant schema	2026-12-31 15:12:08.229568+00	root	root@vm	2026-12-04 01:00:00+00	Chris Prather	chris.prather@tamarou.com
2b50cbd67355a3f1d1d7fae7a6dd8040e7551e03	098cbfc6b0a6500da7bd3b123a68b1458f81c9f6	entitlement-expired-can-be-refunded	registry	A booking that expired may still be refunded or lose a dispute, keeping its period, in registry and every tenant schema	2026-12-31 15:12:08.258136+00	root	root@vm	2026-12-04 03:00:00+00	Chris Prather	chris.prather@tamarou.com
c2dfc929adf63935b809f0c6ac8bdefc04bce97a	5a82492bb92a3a7d7cd58ea60c89e856585d0498	retire-old-workflows	registry	The old camp, pricing-plan, session and drop/transfer workflows go from registry and every tenant; Solo v4 lists none of their run rights and each v3 holder moves onto it on identical terms	2026-12-31 15:12:08.30636+00	root	root@vm	2026-12-05 01:00:00+00	Chris Prather	chris.prather@tamarou.com
9dbabc5082f6a7e54dc48f2460aa11eecd042641	2f5e59105acec9d6f7b191c517ee2faca173c8cc	drop-old-after-school-tables	registry	The old enrollment, session, waitlist, attendance, drop/transfer, payment-item and pricing-plan tables go from registry and every tenant schema, with their triggers and the waitlist position function	2026-12-31 15:12:08.372394+00	root	root@vm	2026-12-05 02:00:00+00	Chris Prather	chris.prather@tamarou.com
5be0db19c0839011877646053c0c404c5e7d86c8	a6af1b057cd8421ba9a09708819e53f2b214c6ba	registry-resource-names-unique	registry	A name identifies one of registry's resources: the platform's rights and allowances are found by it	2026-12-31 15:12:09.242064+00	root	root@vm	2026-12-09 07:00:00+00	Chris Prather	chris.prather@tamarou.com
9bc75ef2baeba13707247aef39ca14a245743584	02785bc88c2e2865d1f9dbb2c36592709699a17d	retire-registry-storefront-session	registry	Registry's tiny-art-empire storefront project and its registration event go, and registry's program types lose the unused enrollment_rules and default_price keys	2026-12-31 15:12:08.410207+00	root	root@vm	2026-12-05 03:00:00+00	Chris Prather	chris.prather@tamarou.com
7396b946e071e10c1b0cf8f3420557f0b0f0db0d	fde1f7bf0fc9ce4335870a5568e00a6dedc935a7	signup-limit-settings	registry	A platform setting Alex can change without a deploy: how many studios one IP may sign up a day	2026-12-31 15:12:08.440579+00	root	root@vm	2026-12-05 04:00:00+00	Chris Prather	chris.prather@tamarou.com
47aba18f18c52d2ad673698ed073fc132f3951f0	3b07e59e9e0495b0072b0dccdeeccdc7d4da48d2	metering-events	registry	The ledger of metered uses in registry and every tenant schema, and registry's own new studio signup resource, offer and entitlement	2026-12-31 15:12:08.485763+00	root	root@vm	2026-12-06 01:00:00+00	Chris Prather	chris.prather@tamarou.com
16a8386bc734b33c1bd052fddfbe34bb30b6d6cd	305db70e8144f663ba2e31cabd332f7b9781bead	metering-backfill	registry	Sent emails and workflow runs already on record become backfilled metering events in registry and every tenant schema, never reported to Stripe	2026-12-31 15:12:08.529056+00	root	root@vm	2026-12-06 02:00:00+00	Chris Prather	chris.prather@tamarou.com
a9168d203cd84803edc1938bbe949cbcd13041cb	a667a2fbb100c1fcfd0e801d1720bd511d6fe2e1	offer-version-meters	registry	Offer versions carry meters and holder allowances, resources carry everyone-limits, in registry and every tenant schema	2026-12-31 15:12:08.568179+00	root	root@vm	2026-12-06 03:00:00+00	Chris Prather	chris.prather@tamarou.com
86a289bca6302da73c51535da49c651b44dffbc7	b6480ab0b4e450801e19feab06dee7df2ae7dbbc	solo-v5-metering	registry	Solo v5 meters email sends and workflow runs at $0 and allows 200 bulk emails until a domain is verified; each v4 holder moves onto it; the daily mail cap setting goes	2026-12-31 15:12:08.613356+00	root	root@vm	2026-12-06 04:00:00+00	Chris Prather	chris.prather@tamarou.com
9efab4d5030004e4dffa10ef7cd1811c81e37edd	2f47c40ddb47739dd0de87381760ff2793dc4c67	messages-cancelled	registry	Staff can cancel a scheduled message not yet sent: messages.cancelled_at in registry and every tenant schema	2026-12-31 15:12:08.643501+00	root	root@vm	2026-12-06 05:00:00+00	Chris Prather	chris.prather@tamarou.com
e9cca098769072ef3e0bc99616a258e52039c5bb	f74bfb0dbbd74102948556579a40d769a3181ee0	signup-daily-limit	registry	Ten new studio signups a day by the New York date; waitlist entries and notifications can be held by a person with no account, in registry and every tenant schema	2026-12-31 15:12:08.699794+00	root	root@vm	2026-12-06 06:00:00+00	Chris Prather	chris.prather@tamarou.com
e543339f79ec4ba87def50060e5109e05c7b45a2	9b1119d54edf68f2d2beede5942b67be3908b334	signup-waitlist-notification-types	registry	A person waiting for a studio signup place is told they joined, that a place is theirs, and that it lapsed	2026-12-31 15:12:08.726925+00	root	root@vm	2026-12-06 07:00:00+00	Chris Prather	chris.prather@tamarou.com
ebd1d867cca0ce35f6d943ddf48b68fdeab47cae	5d04ce4f7e924b4ea43426d66adb153f1d1cffa2	tenant-signup-checks-place	registry	Registry's stored tenant-signup is cleared so import rebuilds it with a first step that checks for a place	2026-12-31 15:12:08.757375+00	root	root@vm	2026-12-06 08:00:00+00	Chris Prather	chris.prather@tamarou.com
2f6bfe5ebd8457fe700e62c9ca531162ac34ef20	8c23db240d94436d8138608eb709b2b448b6295c	metering-stripe-customers	registry	A tenant holder's Stripe Customer and an entitlement's $0 metered subscription are stored once, in registry and every tenant schema	2026-12-31 15:12:08.795695+00	root	root@vm	2026-12-06 09:00:00+00	Chris Prather	chris.prather@tamarou.com
929c102816dca299c9b2bd4d2633b29dcb0439fe	0e894769047c1af50356a6ec559b73178d80d7e7	metering-subscription-replaceable	registry	An entitlement's Stripe subscription, once recorded as ended, may be replaced by a new one; a live id is still never overwritten	2026-12-31 15:12:08.827857+00	root	root@vm	2026-12-06 10:00:00+00	Chris Prather	chris.prather@tamarou.com
6f5828c7b7a5d2294dfdb53148f20945f66e6581	4af1270537b9c2d8114b93b8a60f0dbcf2039e5d	oauth-connector	registry	OAuth clients, authorization codes and tokens for the Claude connector, in registry and every tenant schema	2026-12-31 15:12:08.866628+00	root	root@vm	2026-12-07 00:00:00+00	Chris Prather	chris.prather@tamarou.com
c07973a4348560c47e25db4eb3df62c2043f525c	36ccf1e215b66bfae28c783aefc13c192c500bd2	users-finances	registry	A studio's users carry a finances flag, so an administrator can let a staff member see the money	2026-12-31 15:12:08.897483+00	root	root@vm	2026-12-07 01:00:00+00	Chris Prather	chris.prather@tamarou.com
d5f511f7f2d8213e93f9ffbef42031b072c3e9a9	daff9567b197749fbac7124da1cd66447996bb26	copy-user-resets-finances	registry	copy_user never carries a finances grant from one studio's users row into another's	2026-12-31 15:12:08.927297+00	root	root@vm	2026-12-07 02:00:00+00	Chris Prather	chris.prather@tamarou.com
da31dcbedc2f5d924523e6731cf917bda0bb9a72	68cee3d207c49df71d53784000ebfbd4d7318e4b	connector-tool-calls-meter	registry	Every MCP tool call is one use on an unpriced connector_tool_calls meter, in the ledger of registry and every tenant schema	2026-12-31 15:12:08.965835+00	root	root@vm	2026-12-08 00:00:00+00	Chris Prather	chris.prather@tamarou.com
a9e868047b2715090eff2512e29f3c93552aeb65	999f956990a42bdb072ab895d96279fcd270bba6	tenant-signup-review-label	registry	The stored tenant-signup review step is labelled "Review and create", not "Review and pay"	2026-12-31 15:12:08.99339+00	root	root@vm	2026-12-09 00:00:00+00	Chris Prather	chris.prather@tamarou.com
914e4acb54bce95c07c93d4b6ecd0b40d80ab90a	0f317a09df737d9c1263049b5abee316a4cb1fee	workflow-builder-admin-only	registry	The workflow builder is for admins alone: stored workflow-creation roles narrowed in registry and every tenant schema	2026-12-31 15:12:09.030592+00	root	root@vm	2026-12-09 01:00:00+00	Chris Prather	chris.prather@tamarou.com
d36e99994ef9be9065e846bb27dcddd874273fa4	e477519dc4e8ce22f4b7f41837178398c15775c8	payments-pending-refunds-index	registry	A GIN index on payments.metadata pending_refunds backs the held-refund lookup, in registry and every tenant schema	2026-12-31 15:12:09.069219+00	root	root@vm	2026-12-09 02:00:00+00	Chris Prather	chris.prather@tamarou.com
a2bad3d506d9955b315a27ff0f3b50335ca2430f	1484ba3508e2298f19a39de4fe071345ef268231	clone-schema-keeps-triggers	registry	clone_schema keeps deferrable, WHEN and UPDATE OF on triggers; registry.sync_tenant_code re-copies functions and triggers into every tenant	2026-12-31 15:12:09.106369+00	root	root@vm	2026-12-09 03:00:00+00	Chris Prather	chris.prather@tamarou.com
8094eb31ac6b4bf6c669d1dbcc315dedfabfa6b0	7d8989844cf672001f9935fb811b3e0656408130	platform-term-trigger-isolation-note	registry	The platform-term overlap trigger's function states in a comment that it is race-safe only under READ COMMITTED	2026-12-31 15:12:09.139944+00	root	root@vm	2026-12-09 04:00:00+00	Chris Prather	chris.prather@tamarou.com
3bae01efa9f31c21e2d49a97ccb4301eb50e96c8	d9f1fd19432e95d041de6e204d36c2be0b3139a4	entitlement-integrity-guards	registry	An entitlement's payer is never its holder and a child's is always named; an active period shortens only by ending or an in-place change	2026-12-31 15:12:09.175658+00	root	root@vm	2026-12-09 05:00:00+00	Chris Prather	chris.prather@tamarou.com
9612cc39be8ffda2fdc147f94754cc195e6d5c1c	4e7e74b2118fd3172147aa3e2da65aa0593f19fe	entitlement-schedule-kinds-listed	registry	The one-phase exclusion names the schedule plan kind instead of denying the discrete ones, and holds are indexed by resource	2026-12-31 15:12:09.210978+00	root	root@vm	2026-12-09 06:00:00+00	Chris Prather	chris.prather@tamarou.com
da2adcd9ce4d7b2b7b79b658a4118eea2b733d46	481d745e5d59c38b5128ccc3f56d00383190c72d	workflow-provenance	registry	Each workflow records which tenant authored it and whether it is disabled, in registry and every tenant schema	2026-12-31 15:12:09.282479+00	root	root@vm	2026-12-10 08:00:00+00	Chris Prather	chris.prather@tamarou.com
0b92ea193f3bed6947e3a21d0f62dd493797cd56	1aed72cfa5426f121905de5173271222c4eef2f0	own-workflow-run-rights	registry	A tenant holds a $0 run right to each workflow it authors, and its entitlements name their holder in registry.tenants	2026-12-31 15:12:09.311878+00	root	root@vm	2026-12-11 09:00:00+00	Chris Prather	chris.prather@tamarou.com
2b19925d649fd1fd59eef1c3431145e09dc8c977	77387ab480e1164374a69c87e9b0f3dc60214283	metering-events-holder-in-registry	registry	A tenant schema's metering events name their holder in registry.tenants, so a use of an author's workflow is held by the tenant that ran it	2026-12-31 15:12:09.344034+00	root	root@vm	2026-12-11 10:00:00+00	Chris Prather	chris.prather@tamarou.com
f4e167fb918bfefdcd792b9223bc68a1e0b92cd9	8b90635103ee57681bea1ef147179f97b2bdae03	allowance-per-entitlement	registry	An allowance may count per holder (every use) or per entitlement (each pack its own)	2026-12-31 15:12:09.378797+00	root	root@vm	2026-12-12 09:00:00+00	Chris Prather	chris.prather@tamarou.com
f97a488e4ab302f0815719be7a9e438d7d91fc3d	9a1bcf8a8d46ff59ce862f3db4ebb5eee55aff03	drop-stale-admin-task-selection	registry	Remove the admin dashboard's leftover step naming the deleted AdminTaskSelection class	2026-12-31 15:12:09.41909+00	root	root@vm	2026-12-14 09:00:00+00	Chris Prather	chris.prather@tamarou.com
1573e23b9566590610e5fe7d88c91e86715f6976	57d8317f2982a98986816264be7478ed082a12b1	rebuild-stale-location-management	registry	Remove the location-management stored before its YAML grew to four steps, so import rebuilds it	2026-12-31 15:12:09.456429+00	root	root@vm	2026-12-14 09:30:00+00	Chris Prather	chris.prather@tamarou.com
693d4318d40047a749eadd420e5b1c1efe492c6b	6ffb36629a3311e6652627f775cca1fd81b2a221	retire-stale-workflows	registry	Seven dead or superseded workflows are deleted; Solo v6 lists no run right for them	2026-12-31 15:12:09.521394+00	root	root@vm	2026-12-14 10:00:00+00	Chris Prather	chris.prather@tamarou.com
77a31ef8fd0a0b87ddbeb57c0885772f412d8614	d4a68882b6413a8d332d0bca2a449c4d1fcd6b4c	tenant-brands	registry	registry.tenant_brands: one brand row per tenant (display name, accent, logo), seeded with the platform's	2026-12-31 15:12:09.560735+00	root	root@vm	2026-12-15 09:00:00+00	Chris Prather	chris.prather@tamarou.com
10b1015b10bbed3aa18f0794f8ba1b70eb219ca2	ffae2b77ee720f474879d063b25bae36f1864a35	tenant-not-studio-labels	registry	Stored step labels and workflow descriptions that called the customer organisation a studio say tenant, in registry and every tenant schema; tenant edits are kept	2026-12-31 15:12:09.601014+00	root	root@vm	2026-12-15 10:00:00+00	Chris Prather	chris.prather@tamarou.com
2b86ec657987335d5051f78f8b4496af4b2141c5	4f0bddb7569b6ebcebf655a8b1f052092de6fcda	workflow-requires-holding	registry	A workflow may require that the tenant hold a named resource; platform-fee-refund-exception requires operator, in registry and every tenant schema	2026-12-31 15:12:09.633665+00	root	root@vm	2026-12-16 09:00:00+00	Chris Prather	chris.prather@tamarou.com
5e6edc78ed324be89f0c9131616c79120a973027	72b06f4327cf7b1b2b50416783753d3e65ba642a	user-creation-people-landing	registry	user-creation's first step names PeopleLanding, the people page's class, in registry and every tenant schema; edited copies are kept	2026-12-31 15:12:09.663742+00	root	root@vm	2026-12-16 10:00:00+00	Chris Prather	chris.prather@tamarou.com
1d99a2f94dc663898153f7ac2b54a919bb443ff3	dee64d0bc5f80aaf4772431c47557bada52857bc	homes-precheck	registry	Before the default homes: stop on edited tenant copies of the home templates, and name each schema whose home metadata the defaults will skip	2026-12-31 15:12:09.689065+00	root	root@vm	2026-12-16 11:00:00+00	Chris Prather	chris.prather@tamarou.com
7bd083af2806121598f6df5a5d76845eaecdb797	ae9b72d350e7b1f5858f797e4580b38d41d70d7e	admin-dashboard-home	registry	admin-dashboard is the admin and staff home: its first step gets home_for, home_rank and the menu, in registry and every tenant schema; edited copies are kept	2026-12-31 15:12:09.723357+00	root	root@vm	2026-12-16 12:00:00+00	Chris Prather	chris.prather@tamarou.com
4ee4d59f4df63051b84ecd7887a5060b3c62d958	4e87bac2ae68407d24c8cf7ff8065fec6c10a202	storefront-family-home	registry	tenant-storefront is the parent and student home: its first step gets home_for, home_rank and the family menu, in registry and every tenant schema whose storefront it is; edited copies are kept	2026-12-31 15:12:09.762421+00	root	root@vm	2026-12-16 13:00:00+00	Chris Prather	chris.prather@tamarou.com
5c351955006fbc2a3b298056dc6b8a31af932a8f	291a6b8cd385a363ab1af50ddbb0ca2fbe789040	homes-precheck-remedy	registry	Name each unedited, unstamped home template copy again, with a remedy that stamps that copy alone	2026-12-31 15:12:09.792349+00	root	root@vm	2026-12-16 14:00:00+00	Chris Prather	chris.prather@tamarou.com
9ffcbf32f474d732bd85afa59ec5b0310d9ec350	28c2cdc324d70affbfc74a790fa4b7634ad2a4e9	shell-precheck	registry	Before the shell: stop on edited template copies that name a removed layout or use an app.css section 13 class, and stamp each unedited, unstamped copy that does, so registry's import refreshes it	2026-12-31 15:12:09.854758+00	root	root@vm	2026-12-16 15:00:00+00	Chris Prather	chris.prather@tamarou.com
45cf97a60bb1287516fdfcbbda3cfa64fa179fff	352b30999e4a60b05a4e6034bec7cb88c5319f81	background-workflows	registry	attendance-check and entitlement-stripe-move are background: background: true merges into their first step's metadata in registry and every tenant schema	2026-12-31 15:12:09.889069+00	root	root@vm	2026-12-17 10:00:00+00	Chris Prather	chris.prather@tamarou.com
e1aa327d7ebf2ee0ec3623b67b2a3268e1abb02b	74a6ae7b74aa62bc166513584cf70545e16ed883	remove-old-layout-rows	registry	Delete registry's rows for layouts/dashboard, default and teacher, which the shell replaced; a release still serving reads them from its own files	2026-12-31 15:12:09.919684+00	root	root@vm	2026-12-17 12:00:00+00	Chris Prather	chris.prather@tamarou.com
eea8d6b14504e61161d4118abb9248c95dec9eb3	99dc080d9d515451f96a807add8834e282ac9c92	program-creation-admin-only	registry	program-creation is admin only: its roles narrow from [admin, staff] to [admin] in registry and every tenant schema; edited copies are kept	2026-12-31 15:12:09.956624+00	root	root@vm	2026-12-17 14:00:00+00	Chris Prather	chris.prather@tamarou.com
069ff918ced172a901319532ea30ae69920cb75f	5978e8bf0148274d48c1b56c8a84d3e112860bcd	tenant-message-reach	registry	registry.tenants.message_reach: whom program and session messages reach (payers, attendees or both); NULL is the default, payers and attendees	2026-12-31 15:12:09.994711+00	root	root@vm	2026-12-17 16:00:00+00	Chris Prather	chris.prather@tamarou.com
85e8cccabda474dc1a87298a3a2bd7633f2c59ff	fff1371d523802464fac3941af9f053f34091f9f	self-offers-never-expire	registry	Every published offer a schema makes to itself says its rights never expire, in registry and every tenant schema, and so does the run right registry is given at import	2026-12-31 15:12:10.039947+00	root	root@vm	2026-12-23 01:00:00+00	Chris Prather	chris.prather@tamarou.com
56c5ed3244577542b4365c03fda2830305240d05	d4a4ef54e12676e6b562cbacd6b9ee1c0b66b579	remove-leftover-template-rows	registry	Delete registry's 31 template rows whose pages were deleted or renamed; a row a registry workflow still uses is kept and named	2026-12-31 15:12:10.078353+00	root	root@vm	2026-12-23 17:25:00+00	Chris Prather	chris.prather@tamarou.com
e6e1aa89c4493a975c64210c50483c537508641d	a03164f86ef540a258a7ea033d12cf1f11bc0cd1	remove-landing-page-row	registry	Delete registry's template row for the old landing page, index; a row a registry workflow step points to is kept and named	2026-12-31 15:12:10.108464+00	root	root@vm	2026-12-23 20:26:00+00	Chris Prather	chris.prather@tamarou.com
4e151067d882d8b9d474781dff139b123bdf6a84	497f4a47eb7176e4d41b20affebc1cca4f1b543a	retire-template-editor	registry	Delete registry's template-editor workflow with its steps and runs, and its entry in each home menu, in registry and every tenant schema; a tenant's own workflow of that slug, and every template row, stay	2026-12-31 15:12:10.142443+00	root	root@vm	2026-12-26 03:10:00+00	Chris Prather	chris.prather@tamarou.com
fae683060671ec26c18e02f906eed84c5eb2ce9f	3697ea40facb4467eb5415a5211cb6a8320d2edb	copy-workflow-without-templates	registry	copy_workflow copies no stored template and links no step to one, in registry and every tenant schema; it drops nothing and changes no row	2026-12-31 15:12:10.173359+00	root	root@vm	2026-12-26 05:00:00+00	Chris Prather	chris.prather@tamarou.com
793f1144c9b6254ede2d56ea6266759a4b34984e	664742c48647aed6949724a80065e695e44ca7d9	theme-pages	registry	theme_pages and theme_settings in registry and every tenant schema: each revision of a tenant's own pages, which version of the theme it is on, and whether its theme is its own	2026-12-31 15:12:10.213254+00	root	root@vm	2026-12-26 17:00:00+00	Chris Prather	chris.prather@tamarou.com
97adff987b717047ea2bcfa03e721433d06f7d79	2fd069c6c68bdcc753cce0e06ba8fa3fd40af1e3	platform-pages-menu	registry	The menu of the platform's home gets an entry for the page editor, in registry alone; a menu that was changed is kept and named	2026-12-31 15:12:10.244372+00	root	root@vm	2026-12-27 06:00:00+00	Chris Prather	chris.prather@tamarou.com
304ca99bd95d2ae894d55a10709212e2eafb1695	f04f657400891f818d5d61419935a0922f1c9a73	magic-link-code-tries	registry	magic_link_tokens.code_tries in registry and every tenant schema: how often the code of a sign-in mail was tried	2026-12-31 15:12:10.27359+00	root	root@vm	2026-12-27 14:00:00+00	Chris Prather	chris.prather@tamarou.com
7cf02bb307120c684526aab40dc1982cd571d1c0	f3bf177dd52dc214421fab4f849108a9395e5cd2	solo-grants-page-editor	registry	Solo v7: v6's terms and set with run:page-editor and without run:template-editor; each active v6 holder moves onto it, and each default admin-dashboard menu, in registry and every tenant schema, gets the page editor's entry	2026-12-31 15:12:10.334677+00	root	root@vm	2026-12-27 23:30:00+00	Chris Prather	chris.prather@tamarou.com
81085d9bd5e67920435a4075d612d7e9f787eaaf	3cb0a404febcd6c5641c35b78e0fa92527fa9bfa	workflow-run-steps	registry	workflow_run_steps in registry and every tenant schema: one row each time a step of a run is processed, with who did it and how it ended	2026-12-31 15:12:10.370793+00	root	root@vm	2026-12-28 06:00:00+00	Chris Prather	chris.prather@tamarou.com
cfbadd1814b924aa3d49b8fa4d872eee45c375e9	0fb0ea6a13276c0f6e693a46ea983f034d483ded	workflow-plain-words	registry	The names and descriptions of the shipped workflows in plain words, in registry and every tenant schema; words that Registry did not write are kept	2026-12-31 15:12:10.410688+00	root	root@vm	2026-12-29 01:30:00+00	Chris Prather	chris.prather@tamarou.com
ec4bca6af18cac831359139ca1202cac970ccec3	b24c2df412e59f8666a89ed30c8f9c1474fad8aa	offers-removed-at	registry	offers.removed_at in registry and every tenant schema: when an offer was removed, empty for one that was not	2026-12-31 15:12:10.439086+00	root	root@vm	2026-12-29 22:30:00+00	Chris Prather	chris.prather@tamarou.com
73e663d7dc4356b5e65fea2fb092a64e80baa531	54b0990d65536f4c8c19e2b2aacf72c228124aaf	solo-grants-offer-withdrawal	registry	Solo v8: v7's terms and set with run:offer-withdrawal; each active v7 holder moves onto it, on the same plan and terms	2026-12-31 15:12:10.494821+00	root	root@vm	2026-12-29 22:40:00+00	Chris Prather	chris.prather@tamarou.com
dc2bbb4b1f6d07a09a370fe712f28d542bf0de70	f8ab804432a977b8a9ed5454c979b42064f8ce84	workflow-step-labels	registry	copy_workflow copies a step's label, and the shipped steps that had none get one, in registry and every tenant schema; steps that a tenant changed are kept	2026-12-31 15:12:10.535412+00	root	root@vm	2026-12-30 09:00:00+00	Chris Prather	chris.prather@tamarou.com
b78dcce1fdc886820fb0d9e823632a3adf7d02e7	e962fdc887c5537100f7d8fb0494390c04bf5138	workflow-runs-starter-index	registry	An index on workflow_runs in registry and every tenant schema, by the person that the data of a run names and when it began	2026-12-31 15:12:10.567724+00	root	root@vm	2026-12-30 09:30:00+00	Chris Prather	chris.prather@tamarou.com
d38ab8f20314cb1fc5021aa3f31b42453b4f6d17	95462b317aa3c5ff1804036d38e5d6a5c7c0c655	usernames-need-not-be-unique	registry	Two accounts may have the same username: users.username has no UNIQUE constraint in registry and every tenant schema	2026-12-31 15:12:10.607793+00	root	root@vm	2026-12-31 09:00:00+00	Chris Prather	chris.prather@tamarou.com
\.


--
-- Data for Name: dependencies; Type: TABLE DATA; Schema: sqitch; Owner: postgres
--

COPY sqitch.dependencies (change_id, type, dependency, dependency_id) FROM stdin;
2960f6c6a1df94ef7f1c75a036db14aefe121bc5	require	users	c9235c00bc368836d5323cd4b98cadfa673aa00e
2abd1a15dc06e9db731062527f8541e8c79ffb6f	require	workflows	2960f6c6a1df94ef7f1c75a036db14aefe121bc5
2abd1a15dc06e9db731062527f8541e8c79ffb6f	require	users	c9235c00bc368836d5323cd4b98cadfa673aa00e
2f7ae3c1f6f41d31425a9ba8fa21f2e73560115c	require	tenant-on-boarding	2abd1a15dc06e9db731062527f8541e8c79ffb6f
5920ebcdc5fd6c9478af9fb1e435aedd26b5b5ce	require	schema-based-multitennancy	2f7ae3c1f6f41d31425a9ba8fa21f2e73560115c
6d1c676dccf7787d99a54edd3ec556193ff0562d	require	schema-based-multitennancy	2f7ae3c1f6f41d31425a9ba8fa21f2e73560115c
4d1cce9dd15eadfe664b1a909c36f1afd6d943f2	require	schema-based-multitennancy	2f7ae3c1f6f41d31425a9ba8fa21f2e73560115c
ac009951a991475b6b82050987874c5e1562b227	require	summer-camp-module	c0bb268a4a0c27a97351166c95d50a5f6d73d0ae
ca85da23e2f52eb6ef3b500530d301617d8d64d3	require	summer-camp-module	c0bb268a4a0c27a97351166c95d50a5f6d73d0ae
ca85da23e2f52eb6ef3b500530d301617d8d64d3	require	program-types	4d1cce9dd15eadfe664b1a909c36f1afd6d943f2
9478a08db15d08f6fae783493e14eb2348a478a4	require	summer-camp-module	c0bb268a4a0c27a97351166c95d50a5f6d73d0ae
9478a08db15d08f6fae783493e14eb2348a478a4	require	program-types	4d1cce9dd15eadfe664b1a909c36f1afd6d943f2
125881c219bfb9b9053e66b6b5fb5fdb720a1ee3	require	program-types	4d1cce9dd15eadfe664b1a909c36f1afd6d943f2
b935f44f3eace95edc2fa318ed7de32c27e8ac1a	require	users	c9235c00bc368836d5323cd4b98cadfa673aa00e
7deaa9fb9f8f3d0309d635af087792c28525f78e	require	summer-camp-module	c0bb268a4a0c27a97351166c95d50a5f6d73d0ae
7deaa9fb9f8f3d0309d635af087792c28525f78e	require	add-user-fields-for-family	b935f44f3eace95edc2fa318ed7de32c27e8ac1a
7deaa9fb9f8f3d0309d635af087792c28525f78e	require	program-types	4d1cce9dd15eadfe664b1a909c36f1afd6d943f2
815c14422aeab29c0c21415ea7e8927785a1c910	require	schema-based-multitennancy	2f7ae3c1f6f41d31425a9ba8fa21f2e73560115c
eee70c0e408183c5d818fa1a6ce7e3b34d3b7cf6	require	payments	815c14422aeab29c0c21415ea7e8927785a1c910
eee70c0e408183c5d818fa1a6ce7e3b34d3b7cf6	require	summer-camp-module	c0bb268a4a0c27a97351166c95d50a5f6d73d0ae
acd808bf85b5a9d8971f598186ced619196ffd0e	require	attendance-tracking	ca85da23e2f52eb6ef3b500530d301617d8d64d3
5ce709b8eff5b3b920e7a675d78bee9dabd98367	require	notifications-and-preferences	acd808bf85b5a9d8971f598186ced619196ffd0e
fbe73787977942423bb4d7ba5dd152c0c1551e38	require	parent-communication-system	5ce709b8eff5b3b920e7a675d78bee9dabd98367
d7d8aaecb2610865fd3801bb68ef57e474b29181	require	enhanced-pricing-model	ac009951a991475b6b82050987874c5e1562b227
8eb88eeec3cb411430882061df8d5563af64ba1c	require	multi-child-data-model	7deaa9fb9f8f3d0309d635af087792c28525f78e
4883848eccc158220c9e751882d20ae963d71f52	require	fix-multi-child-enrollments	8eb88eeec3cb411430882061df8d5563af64ba1c
f6dbddd094284b0b7296c6e8258922882ae24b5d	require	flexible-enrollment-architecture	4883848eccc158220c9e751882d20ae963d71f52
ffe9a13ee38d1ffa2c706750718b34126adfe6e1	require	remove-student-id-foreign-key	f6dbddd094284b0b7296c6e8258922882ae24b5d
3c3d83d65febc9de2fbce70f02fa01b5483736e8	require	waitlist-management	9478a08db15d08f6fae783493e14eb2348a478a4
300e4d9f1d6bafe1b45f937ea482260f3313760d	require	fix-waitlist-reorder	3c3d83d65febc9de2fbce70f02fa01b5483736e8
0903ffab54af2242711b1cb470a44753acf6c9d7	require	fix-waitlist-reorder-v2	300e4d9f1d6bafe1b45f937ea482260f3313760d
acbd53f8d5ddfc205c3c1ca518ed92170803e32c	require	fix-multi-child-enrollments	8eb88eeec3cb411430882061df8d5563af64ba1c
41ae5ed8ebd0150b8a8c2987bdbfd98967252b18	require	fix-waitlist-reorder-v3	0903ffab54af2242711b1cb470a44753acf6c9d7
788f8edbabafb05aef3b90f4b634beb1aaab7b8b	require	payments	815c14422aeab29c0c21415ea7e8927785a1c910
2fc34cc17316d64ee48ef1c04e4d9c5e096b29ba	require	installment-payment-schedules	788f8edbabafb05aef3b90f4b634beb1aaab7b8b
eb5973974d4f4c06b6e5a93c84b5a66bfcd8f342	require	unified-pricing-infrastructure	f61a99336db06d9d07bd30abcf6e18e98d7609ac
20f187ed4e2e4c35404fcb5f7d48df933cebfcd5	require	consolidate-pricing-relationships	eb5973974d4f4c06b6e5a93c84b5a66bfcd8f342
a2248de7c1f81778ea19e6f9bc5c94e806e21268	require	users	c9235c00bc368836d5323cd4b98cadfa673aa00e
a2248de7c1f81778ea19e6f9bc5c94e806e21268	require	schema-based-multitennancy	2f7ae3c1f6f41d31425a9ba8fa21f2e73560115c
afdf73989587e92e423e0b5f643361890a90a860	require	notifications-and-preferences	acd808bf85b5a9d8971f598186ced619196ffd0e
afdf73989587e92e423e0b5f643361890a90a860	require	passwordless-auth	a2248de7c1f81778ea19e6f9bc5c94e806e21268
c0834addb5a970c41dc185be91f226cba562e013	require	notifications-and-preferences	acd808bf85b5a9d8971f598186ced619196ffd0e
5656344b5447eb9e8d5b274f18d9fbfffa20f8d4	require	passwordless-auth	a2248de7c1f81778ea19e6f9bc5c94e806e21268
c3c7ae6599f4db30315a79d7021519f29dafa31d	require	waitlist-management	9478a08db15d08f6fae783493e14eb2348a478a4
b1024a8fd0df88c3fd8a543fb5a09512b3fa1cfb	require	events-and-sessions	5920ebcdc5fd6c9478af9fb1e435aedd26b5b5ce
0d0c296e547099f9f75884c8283a0077920abc8c	require	seed-registry-storefront	b1024a8fd0df88c3fd8a543fb5a09512b3fa1cfb
3c41efd35c15d993a9e2b9e7621c7f14de92649e	require	seed-registry-storefront-v2	0d0c296e547099f9f75884c8283a0077920abc8c
730dfd28d76922a358dc3e5eaeb144725df7111e	require	registry-landing-page-template	3c41efd35c15d993a9e2b9e7621c7f14de92649e
4a34ed08664b5ae39f7caacd4f663285efb88267	require	fix-utf8-mojibake	730dfd28d76922a358dc3e5eaeb144725df7111e
44c65bead55e0a35c5372aa2410a7fe5b3bf0e6b	require	summer-camp-module	c0bb268a4a0c27a97351166c95d50a5f6d73d0ae
44c65bead55e0a35c5372aa2410a7fe5b3bf0e6b	require	tenant-domains	c0834addb5a970c41dc185be91f226cba562e013
c2d827c1542f2cf88b9769412919a1ee176147e7	require	auth-notification-types	afdf73989587e92e423e0b5f643361890a90a860
d8dd117aea69688b601f189b8a05f2cc9975b897	require	payments	815c14422aeab29c0c21415ea7e8927785a1c910
bfb052f4957649f0ccf5c59096ee321a100f2886	require	add-payment-to-enrollments	eee70c0e408183c5d818fa1a6ce7e3b34d3b7cf6
e9ff0519934e4fcea62f4734c5b9d3b20c09ef4c	require	attendance-tracking	ca85da23e2f52eb6ef3b500530d301617d8d64d3
3c299ff8324976d192be357e48699e64c975784f	require	schema-based-multitennancy	2f7ae3c1f6f41d31425a9ba8fa21f2e73560115c
3207dcbdd391a3113f62367a901b0319137093bc	require	stripe-subscription-integration	d7d8aaecb2610865fd3801bb68ef57e474b29181
28e0bf2c6d92e23110f116d7ec4bd11d3a37c607	require	payments	815c14422aeab29c0c21415ea7e8927785a1c910
28e0bf2c6d92e23110f116d7ec4bd11d3a37c607	require	installment-payment-schedules	788f8edbabafb05aef3b90f4b634beb1aaab7b8b
28e0bf2c6d92e23110f116d7ec4bd11d3a37c607	require	add-payment-to-enrollments	eee70c0e408183c5d818fa1a6ce7e3b34d3b7cf6
28e0bf2c6d92e23110f116d7ec4bd11d3a37c607	require	enrollment-payment-dedup	bfb052f4957649f0ccf5c59096ee321a100f2886
28e0bf2c6d92e23110f116d7ec4bd11d3a37c607	require	tenant-stripe-connect	3207dcbdd391a3113f62367a901b0319137093bc
28d74506683168469a7f47f7ba0500804400ebeb	require	unified-pricing-infrastructure	f61a99336db06d9d07bd30abcf6e18e98d7609ac
ab661862f6c5f4126610587fd3e7da46123c2f04	require	remove-pricing-plan-relationship-fields	5f3d84a4d2158ce0ffcfeabc5772970faca7c3d3
ab661862f6c5f4126610587fd3e7da46123c2f04	require	unified-pricing-infrastructure	f61a99336db06d9d07bd30abcf6e18e98d7609ac
ab661862f6c5f4126610587fd3e7da46123c2f04	require	seed-free-platform-plan	28d74506683168469a7f47f7ba0500804400ebeb
a3a7d4de067885cf24f3b965cee829661b4e7c63	require	create-default-pricing-relationships	ab661862f6c5f4126610587fd3e7da46123c2f04
4f5c0e1ad6352f2a79bd35ab6532bea463f381dc	require	seed-free-platform-plan	28d74506683168469a7f47f7ba0500804400ebeb
f2e5326eff1970535911be0d1222e035d521c000	require	create-default-pricing-relationships	ab661862f6c5f4126610587fd3e7da46123c2f04
0efcbdec112780d02871150d379f0e2b07264241	require	suspend-rateless-tenant-plans	f2e5326eff1970535911be0d1222e035d521c000
d685f3eb74071b32ce295c7722ef57a33c66f5d5	require	pricing-plans-amount-cents	0efcbdec112780d02871150d379f0e2b07264241
723b2c3e0164207d1f004b5584857c3f892cb0cc	require	payments-amount-cents	d685f3eb74071b32ce295c7722ef57a33c66f5d5
7299cb40a004b6904fadeecd2da45cb01f18da03	require	schedule-amounts-cents	723b2c3e0164207d1f004b5584857c3f892cb0cc
1e944e76794f6455bcc241ac32a0cf7ad80786f0	require	schedule-amounts-cents	723b2c3e0164207d1f004b5584857c3f892cb0cc
1e944e76794f6455bcc241ac32a0cf7ad80786f0	require	tenant-scoped-payments	28e0bf2c6d92e23110f116d7ec4bd11d3a37c607
124e93eb6de0fd73c5506f9d21d246c748f42f60	require	suspend-rateless-tenant-plans	f2e5326eff1970535911be0d1222e035d521c000
51493d6426abe6800146664a09dd14c4845ef24c	require	webhook-event-dedup	d8dd117aea69688b601f189b8a05f2cc9975b897
38dbe5f9ef7655079f93ab63a547b6ae7ea6c022	require	refund-amounts-cents	7299cb40a004b6904fadeecd2da45cb01f18da03
cd225459045762634487962815fd105ace1caf30	require	flexible-enrollment-architecture	4883848eccc158220c9e751882d20ae963d71f52
4f4968a7059d18a3163416e0754cd69981058282	require	retire-registry-plus-plan	124e93eb6de0fd73c5506f9d21d246c748f42f60
49f1934e333630282a31ceaf6eeb71898b27d9c5	require	set-launch-revenue-share-rate	4f4968a7059d18a3163416e0754cd69981058282
0f7d16835c8b41ad227ab66d68c36003de68fc21	require	seed-tier-pricing-options	49f1934e333630282a31ceaf6eeb71898b27d9c5
20680f8b72d460b535289c226047d46b15a1a499	require	clear-template-import-stamps	0f7d16835c8b41ad227ab66d68c36003de68fc21
a7040f956947ab1eaa9b1eb52dac77c768d24082	require	tenant-slug-lowercase	20680f8b72d460b535289c226047d46b15a1a499
2a46bba61658475c68afeeaf8a8333220197df38	require	session-waitlist-toggle	a7040f956947ab1eaa9b1eb52dac77c768d24082
e5488490cd4c51eeff34b23533b1a576214ba3dc	require	pricing-plan-versions	2a46bba61658475c68afeeaf8a8333220197df38
3b44ac15d9b45f35b00f7fdcb7bc0455f131f2de	require	user-deactivation	e5488490cd4c51eeff34b23533b1a576214ba3dc
5f054736a12b03dd860447d9c5aa4354124fa7fc	require	tenant-signup-drop-plan-page	3b44ac15d9b45f35b00f7fdcb7bc0455f131f2de
a985ade9d594ea8f7f23d090f87782247ab35b1a	require	tenant-created-from-ip	5f054736a12b03dd860447d9c5aa4354124fa7fc
8b18333bb7b02f9e0b7b8bd9a06119c2bdae7f29	require	instalments-declared-in-configuration	a985ade9d594ea8f7f23d090f87782247ab35b1a
482b7ffee557fb56a318a238cad5bfa863c3ebd3	require	payments-carry-instalments	8b18333bb7b02f9e0b7b8bd9a06119c2bdae7f29
0b109058cb119603bba20014e1c322f8cdbb41bd	require	platform-settings	482b7ffee557fb56a318a238cad5bfa863c3ebd3
9226348ab8a8de0a5d645aab5a60e085d9e5603e	require	magic-link-expiry-one-hour	0b109058cb119603bba20014e1c322f8cdbb41bd
36339a19600bb0603d8b549e379a84d2f4c31770	require	payments-record-platform-fee	9226348ab8a8de0a5d645aab5a60e085d9e5603e
4b26e805ef3f76017e8e2f48bb26f096032c5544	require	waitlist-joined-notification-type	36339a19600bb0603d8b549e379a84d2f4c31770
003b7c0f8200f5fd1ec223e09741654ae9662a4a	require	domain-notification-types	4b26e805ef3f76017e8e2f48bb26f096032c5544
9d8ffe01420a63c9d947f43cfd750757da3dcb62	require	send-cap-setting	003b7c0f8200f5fd1ec223e09741654ae9662a4a
61e86b5860902410a8a28e1a212b299689d11a00	require	workflow-step-label	9d8ffe01420a63c9d947f43cfd750757da3dcb62
f4e3c4f22d425732fcbe9751b2cc4f11b83c9b0a	require	collapse-platform-tenant	61e86b5860902410a8a28e1a212b299689d11a00
b6a2f0778c5f1b8c4f45841129ee9a2d52a1e91a	require	tenant-users-role	f4e3c4f22d425732fcbe9751b2cc4f11b83c9b0a
ca6fec4debbcbf8af172ae04d882036c4b0d132a	require	platform-tenant-unlinks-solo	b6a2f0778c5f1b8c4f45841129ee9a2d52a1e91a
98439380cc75400ca65bc48ee27e7f19a20981df	require	operator-right	ca6fec4debbcbf8af172ae04d882036c4b0d132a
bea3ff7c2f9ee2383a93a41094664bc77bc8e1d7	require	waitlist-offer-notification-types	98439380cc75400ca65bc48ee27e7f19a20981df
e8b8d42aaf2238ce300b9a8934a881ddf24eeeb1	require	tenant-stripe-account-unique	bea3ff7c2f9ee2383a93a41094664bc77bc8e1d7
a672b8f94e5d63882b800757856c05f9cd461fec	require	webhook-events-connect-payload	e8b8d42aaf2238ce300b9a8934a881ddf24eeeb1
47c63377bec3e8cbec9e1027d6b00ebefef03401	require	pricing-plan-rate-check	a672b8f94e5d63882b800757856c05f9cd461fec
25b283927f9405f30b299027f21e58d81f242400	require	payments-platform-fee-refunded	47c63377bec3e8cbec9e1027d6b00ebefef03401
b1afd3dadcbc64642cf1280bb90f683e3aa7e214	require	tenant-plan-has-rate	25b283927f9405f30b299027f21e58d81f242400
4693a092868c7a89538d03a8d72be9ba8a383922	require	priceops-offer-versions	b1afd3dadcbc64642cf1280bb90f683e3aa7e214
9c29b9f3efcea6df803676964f375f39e1b2f9cb	require	priceops-offer-policies	4693a092868c7a89538d03a8d72be9ba8a383922
44af8b065e0e4213dd2658b391307be392b6330a	require	priceops-entitlements	9c29b9f3efcea6df803676964f375f39e1b2f9cb
7aa55c6bc7e28c6e05f161d2c4b9a0297c54b97c	require	priceops-entitlement-one-phase	44af8b065e0e4213dd2658b391307be392b6330a
f9f623bf03447c600f457a7eda26623fe0261165	require	priceops-entitlement-units	7aa55c6bc7e28c6e05f161d2c4b9a0297c54b97c
f4bafd47b218c3ced235d8f4d268ac6f97e74a11	require	priceops-entitlement-lifecycle	f9f623bf03447c600f457a7eda26623fe0261165
c10baef3750b3cb270c857057a98d09391b041a9	require	bootstrap-platform-offers	f4bafd47b218c3ced235d8f4d268ac6f97e74a11
bc3408ec460bb93f449568284cc0d84a5f9e9ab5	require	priceops-occurrence-resources	c10baef3750b3cb270c857057a98d09391b041a9
c12f623ddfbb54d4c55ae4ec2866f0df51b710ca	require	operator-right-entitlement	bc3408ec460bb93f449568284cc0d84a5f9e9ab5
4b0a66a2145016179573b21f17579912018052d5	require	self-offer-guard	c12f623ddfbb54d4c55ae4ec2866f0df51b710ca
53fbbe230350dec54c28791a4e837b9f7cd8f792	require	platform-entitlement-one-in-effect	4b0a66a2145016179573b21f17579912018052d5
c64592d9d2dde57f3eec4c6ebbb3659cb063743b	require	platform-entitlement-replaces-plan-link	53fbbe230350dec54c28791a4e837b9f7cd8f792
f0a4f55ba657aa26ca574bf9ba40872cf441059f	require	offer-publishing-adds-percentage-of-sales	c64592d9d2dde57f3eec4c6ebbb3659cb063743b
62388102bfbedfdd7640f8b026241a36b5f57ab5	require	offer-publishing-adds-use-policy	f0a4f55ba657aa26ca574bf9ba40872cf441059f
73a3d860a6912b73de7c53a9a01b84d88cb98c6f	require	offer-publishing-adds-resource-step	62388102bfbedfdd7640f8b026241a36b5f57ab5
d8a9b842a07bd75be465900ed0d5bb00f05a2fde	require	offer-publishing-adds-refund-policy	73a3d860a6912b73de7c53a9a01b84d88cb98c6f
48de20285d571433867e32335386b105696fba0e	require	offer-publishing-adds-change-policy	d8a9b842a07bd75be465900ed0d5bb00f05a2fde
49a28efbfc9b2d28e6e167b3c4e60a7d416badfc	require	offer-publishing-adds-expiry-policy	48de20285d571433867e32335386b105696fba0e
cd855e623cbb9cf7e60b1c5d2e3d6a15a6e5d864	require	platform-offer-to-tenants-guard	49a28efbfc9b2d28e6e167b3c4e60a7d416badfc
8ad790e56f462911d4768cd91c094d64343c1e8e	require	platform-offer-resource-keeps-name	cd855e623cbb9cf7e60b1c5d2e3d6a15a6e5d864
abddbe52ed4533f4efc0bb4423aec799763ee573	require	payments-offer-version-stamp	8ad790e56f462911d4768cd91c094d64343c1e8e
9ec6474834d9d6fc8e43ac0f336626e4d837c222	require	drop-pricing-relationships	abddbe52ed4533f4efc0bb4423aec799763ee573
4c1f74488040d08e3d9e72887d056cd5ab60c65f	require	remove-free-platform-plan	9ec6474834d9d6fc8e43ac0f336626e4d837c222
7f159e1fb1795c0da3731556dc2c8c4ffe5d4f33	require	entitlement-uses	4c1f74488040d08e3d9e72887d056cd5ab60c65f
f0fed98016186cb02bfc0481f9e5360d9c621332	require	holds-placed-at	7f159e1fb1795c0da3731556dc2c8c4ffe5d4f33
2860defe903d61948ef856ce7a5bdd386dcdbda0	require	entitlement-refunds-per-entitlement	f0fed98016186cb02bfc0481f9e5360d9c621332
c210cfe77ab168e5efbd5bcd0dcff7bf4d2bc4a6	require	retire-unpublished-platform-plans	2860defe903d61948ef856ce7a5bdd386dcdbda0
140a3f0a370b0c376d380c3f46afbb1443facee7	require	holds-lifetime	c210cfe77ab168e5efbd5bcd0dcff7bf4d2bc4a6
fea14fe6fc7f251f8bdf86a66fb4345a7b7fbbbf	require	retire-launch-rate-marker	140a3f0a370b0c376d380c3f46afbb1443facee7
67fc57895824976451550fb437a642ca0f07a778	require	entitlement-stripe-move-adds-dispute-step	fea14fe6fc7f251f8bdf86a66fb4345a7b7fbbbf
ad67f3eca9776f5999c39c65df263fdbf4724adb	require	drop-tenant-billing-columns	67fc57895824976451550fb437a642ca0f07a778
dbbc9c8c85556862d3742c17b98211058384d8d9	require	workflow-roles-data	ad67f3eca9776f5999c39c65df263fdbf4724adb
ad814aaf80548100a79610c9aa3d848555116901	require	attendance-check-drops-schedule-next	dbbc9c8c85556862d3742c17b98211058384d8d9
ac0e104c608ea826e424a905464b7fb7bbf5f66a	require	offer-version-resource-set	ad814aaf80548100a79610c9aa3d848555116901
c4577f9ed002d22ef252cde75c41fef3d61212e0	require	workflow-run-entitlements	ac0e104c608ea826e424a905464b7fb7bbf5f66a
555dfe51268290f1d67b6a9afd2bc657dc3a6e48	require	location-time-zone	c4577f9ed002d22ef252cde75c41fef3d61212e0
d37b390cab22dfc0184121debf99110ed1c70e53	require	entitlement-terms-version	555dfe51268290f1d67b6a9afd2bc657dc3a6e48
e457e55538adbe6fca95c5612401000fa7b33f50	require	solo-grants-workflow-set	d37b390cab22dfc0184121debf99110ed1c70e53
7ff2f2f6f557429c874e03b97ba70a6832c0d2f0	require	registry-run-right-at-import	e457e55538adbe6fca95c5612401000fa7b33f50
f6d351ef0625ac816b0c5c8af9e8c114f47a8a80	require	template-editor-admin-only	7ff2f2f6f557429c874e03b97ba70a6832c0d2f0
3a2b3f6f7c975fad6bd6ebf6cf6f1a29d9126bf3	require	solo-grants-session-workflows	f6d351ef0625ac816b0c5c8af9e8c114f47a8a80
1fc697a1697ca1691fd16713ed3f44f3c69bdb7d	require	session-resources	3a2b3f6f7c975fad6bd6ebf6cf6f1a29d9126bf3
ef54a8998315efad90d1d17e28655804ae89c02d	require	priceops-session-vocabulary	1fc697a1697ca1691fd16713ed3f44f3c69bdb7d
92b24fc832c751c3e379f8f5ee39b197ef0e003a	require	entitlement-past-due-and-transfer	ef54a8998315efad90d1d17e28655804ae89c02d
f1efe1aba6ecc1aeceff4dd1c3d00a01390fe10a	require	entitlement-uses-per-day	92b24fc832c751c3e379f8f5ee39b197ef0e003a
289d691cfe2233b10e76ddb5da8855573e65716a	require	waitlist-entries	f1efe1aba6ecc1aeceff4dd1c3d00a01390fe10a
4bacd8baf5a866d87fc5edf3508822d0803d7b8b	require	instalment-payment-plans	289d691cfe2233b10e76ddb5da8855573e65716a
11e424ad0d774c0125663cc2fce23c808ce35330	require	entitlement-requests	4bacd8baf5a866d87fc5edf3508822d0803d7b8b
8e9e120f4debf9b877d91a67333f4ef3cb1d0c8c	require	parallel-session-days	11e424ad0d774c0125663cc2fce23c808ce35330
952cbce5312b577296dd089916345a46f0931db9	require	offer-publishing-asks-approval	8e9e120f4debf9b877d91a67333f4ef3cb1d0c8c
e79111c004df75507ff3bed5723c92c2c8671c34	require	payments-status-adds-cancelled	952cbce5312b577296dd089916345a46f0931db9
97e97bc5542edc8e579815ba2484a8f846dba134	require	entitlement-change-adds-destination	e79111c004df75507ff3bed5723c92c2c8671c34
4c8036a9097644286bc68e1f959b9c8c728a37fd	require	entitlement-refunds-name-their-payment	97e97bc5542edc8e579815ba2484a8f846dba134
de5b5e62828dee6a159079ae35348ad77499b948	require	entitlement-change-adds-decide	4c8036a9097644286bc68e1f959b9c8c728a37fd
d6d73ab91539a193b53ded6e0bf0d2dc9c713f35	require	entitlement-refund-adds-approval	de5b5e62828dee6a159079ae35348ad77499b948
056653080f1b04181cdfee3fa655deeff7ad3169	require	entitlement-requests-adds-moot	d6d73ab91539a193b53ded6e0bf0d2dc9c713f35
c60d49da268b19878952e993d87a8d1991c85787	require	entitlement-change-adds-approval	056653080f1b04181cdfee3fa655deeff7ad3169
d06db825aac19d0762b5f6e9eff73d309b754e26	require	waitlist-offer-lapse-notification-types	c60d49da268b19878952e993d87a8d1991c85787
2b50cbd67355a3f1d1d7fae7a6dd8040e7551e03	require	entitlement-uses-credit-only-absent	d06db825aac19d0762b5f6e9eff73d309b754e26
c2dfc929adf63935b809f0c6ac8bdefc04bce97a	require	entitlement-expired-can-be-refunded	2b50cbd67355a3f1d1d7fae7a6dd8040e7551e03
9dbabc5082f6a7e54dc48f2460aa11eecd042641	require	retire-old-workflows	c2dfc929adf63935b809f0c6ac8bdefc04bce97a
9bc75ef2baeba13707247aef39ca14a245743584	require	drop-old-after-school-tables	9dbabc5082f6a7e54dc48f2460aa11eecd042641
7396b946e071e10c1b0cf8f3420557f0b0f0db0d	require	retire-registry-storefront-session	9bc75ef2baeba13707247aef39ca14a245743584
47aba18f18c52d2ad673698ed073fc132f3951f0	require	signup-limit-settings	7396b946e071e10c1b0cf8f3420557f0b0f0db0d
16a8386bc734b33c1bd052fddfbe34bb30b6d6cd	require	metering-events	47aba18f18c52d2ad673698ed073fc132f3951f0
a9168d203cd84803edc1938bbe949cbcd13041cb	require	metering-backfill	16a8386bc734b33c1bd052fddfbe34bb30b6d6cd
86a289bca6302da73c51535da49c651b44dffbc7	require	offer-version-meters	a9168d203cd84803edc1938bbe949cbcd13041cb
9efab4d5030004e4dffa10ef7cd1811c81e37edd	require	solo-v5-metering	86a289bca6302da73c51535da49c651b44dffbc7
e9cca098769072ef3e0bc99616a258e52039c5bb	require	messages-cancelled	9efab4d5030004e4dffa10ef7cd1811c81e37edd
e543339f79ec4ba87def50060e5109e05c7b45a2	require	signup-daily-limit	e9cca098769072ef3e0bc99616a258e52039c5bb
ebd1d867cca0ce35f6d943ddf48b68fdeab47cae	require	signup-waitlist-notification-types	e543339f79ec4ba87def50060e5109e05c7b45a2
2f6bfe5ebd8457fe700e62c9ca531162ac34ef20	require	tenant-signup-checks-place	ebd1d867cca0ce35f6d943ddf48b68fdeab47cae
929c102816dca299c9b2bd4d2633b29dcb0439fe	require	metering-stripe-customers	2f6bfe5ebd8457fe700e62c9ca531162ac34ef20
6f5828c7b7a5d2294dfdb53148f20945f66e6581	require	metering-subscription-replaceable	929c102816dca299c9b2bd4d2633b29dcb0439fe
c07973a4348560c47e25db4eb3df62c2043f525c	require	oauth-connector	6f5828c7b7a5d2294dfdb53148f20945f66e6581
d5f511f7f2d8213e93f9ffbef42031b072c3e9a9	require	users-finances	c07973a4348560c47e25db4eb3df62c2043f525c
da31dcbedc2f5d924523e6731cf917bda0bb9a72	require	copy-user-resets-finances	d5f511f7f2d8213e93f9ffbef42031b072c3e9a9
a9e868047b2715090eff2512e29f3c93552aeb65	require	connector-tool-calls-meter	da31dcbedc2f5d924523e6731cf917bda0bb9a72
914e4acb54bce95c07c93d4b6ecd0b40d80ab90a	require	tenant-signup-review-label	a9e868047b2715090eff2512e29f3c93552aeb65
d36e99994ef9be9065e846bb27dcddd874273fa4	require	workflow-builder-admin-only	914e4acb54bce95c07c93d4b6ecd0b40d80ab90a
a2bad3d506d9955b315a27ff0f3b50335ca2430f	require	payments-pending-refunds-index	d36e99994ef9be9065e846bb27dcddd874273fa4
8094eb31ac6b4bf6c669d1dbcc315dedfabfa6b0	require	clone-schema-keeps-triggers	a2bad3d506d9955b315a27ff0f3b50335ca2430f
3bae01efa9f31c21e2d49a97ccb4301eb50e96c8	require	platform-term-trigger-isolation-note	8094eb31ac6b4bf6c669d1dbcc315dedfabfa6b0
9612cc39be8ffda2fdc147f94754cc195e6d5c1c	require	entitlement-integrity-guards	3bae01efa9f31c21e2d49a97ccb4301eb50e96c8
5be0db19c0839011877646053c0c404c5e7d86c8	require	entitlement-schedule-kinds-listed	9612cc39be8ffda2fdc147f94754cc195e6d5c1c
da2adcd9ce4d7b2b7b79b658a4118eea2b733d46	require	registry-resource-names-unique	5be0db19c0839011877646053c0c404c5e7d86c8
0b92ea193f3bed6947e3a21d0f62dd493797cd56	require	workflow-provenance	da2adcd9ce4d7b2b7b79b658a4118eea2b733d46
2b19925d649fd1fd59eef1c3431145e09dc8c977	require	own-workflow-run-rights	0b92ea193f3bed6947e3a21d0f62dd493797cd56
f4e167fb918bfefdcd792b9223bc68a1e0b92cd9	require	metering-events-holder-in-registry	2b19925d649fd1fd59eef1c3431145e09dc8c977
f97a488e4ab302f0815719be7a9e438d7d91fc3d	require	allowance-per-entitlement	f4e167fb918bfefdcd792b9223bc68a1e0b92cd9
1573e23b9566590610e5fe7d88c91e86715f6976	require	drop-stale-admin-task-selection	f97a488e4ab302f0815719be7a9e438d7d91fc3d
693d4318d40047a749eadd420e5b1c1efe492c6b	require	drop-stale-admin-task-selection	f97a488e4ab302f0815719be7a9e438d7d91fc3d
77a31ef8fd0a0b87ddbeb57c0885772f412d8614	require	retire-stale-workflows	693d4318d40047a749eadd420e5b1c1efe492c6b
10b1015b10bbed3aa18f0794f8ba1b70eb219ca2	require	tenant-brands	77a31ef8fd0a0b87ddbeb57c0885772f412d8614
2b86ec657987335d5051f78f8b4496af4b2141c5	require	tenant-not-studio-labels	10b1015b10bbed3aa18f0794f8ba1b70eb219ca2
5e6edc78ed324be89f0c9131616c79120a973027	require	workflow-requires-holding	2b86ec657987335d5051f78f8b4496af4b2141c5
1d99a2f94dc663898153f7ac2b54a919bb443ff3	require	user-creation-people-landing	5e6edc78ed324be89f0c9131616c79120a973027
7bd083af2806121598f6df5a5d76845eaecdb797	require	homes-precheck	1d99a2f94dc663898153f7ac2b54a919bb443ff3
4ee4d59f4df63051b84ecd7887a5060b3c62d958	require	admin-dashboard-home	7bd083af2806121598f6df5a5d76845eaecdb797
5c351955006fbc2a3b298056dc6b8a31af932a8f	require	storefront-family-home	4ee4d59f4df63051b84ecd7887a5060b3c62d958
9ffcbf32f474d732bd85afa59ec5b0310d9ec350	require	homes-precheck-remedy	5c351955006fbc2a3b298056dc6b8a31af932a8f
45cf97a60bb1287516fdfcbbda3cfa64fa179fff	require	shell-precheck	9ffcbf32f474d732bd85afa59ec5b0310d9ec350
e1aa327d7ebf2ee0ec3623b67b2a3268e1abb02b	require	background-workflows	45cf97a60bb1287516fdfcbbda3cfa64fa179fff
eea8d6b14504e61161d4118abb9248c95dec9eb3	require	remove-old-layout-rows	e1aa327d7ebf2ee0ec3623b67b2a3268e1abb02b
069ff918ced172a901319532ea30ae69920cb75f	require	program-creation-admin-only	eea8d6b14504e61161d4118abb9248c95dec9eb3
85e8cccabda474dc1a87298a3a2bd7633f2c59ff	require	tenant-message-reach	069ff918ced172a901319532ea30ae69920cb75f
56c5ed3244577542b4365c03fda2830305240d05	require	self-offers-never-expire	85e8cccabda474dc1a87298a3a2bd7633f2c59ff
e6e1aa89c4493a975c64210c50483c537508641d	require	remove-leftover-template-rows	56c5ed3244577542b4365c03fda2830305240d05
4e151067d882d8b9d474781dff139b123bdf6a84	require	remove-landing-page-row	e6e1aa89c4493a975c64210c50483c537508641d
fae683060671ec26c18e02f906eed84c5eb2ce9f	require	retire-template-editor	4e151067d882d8b9d474781dff139b123bdf6a84
793f1144c9b6254ede2d56ea6266759a4b34984e	require	copy-workflow-without-templates	fae683060671ec26c18e02f906eed84c5eb2ce9f
97adff987b717047ea2bcfa03e721433d06f7d79	require	theme-pages	793f1144c9b6254ede2d56ea6266759a4b34984e
304ca99bd95d2ae894d55a10709212e2eafb1695	require	platform-pages-menu	97adff987b717047ea2bcfa03e721433d06f7d79
7cf02bb307120c684526aab40dc1982cd571d1c0	require	magic-link-code-tries	304ca99bd95d2ae894d55a10709212e2eafb1695
81085d9bd5e67920435a4075d612d7e9f787eaaf	require	solo-grants-page-editor	7cf02bb307120c684526aab40dc1982cd571d1c0
cfbadd1814b924aa3d49b8fa4d872eee45c375e9	require	workflow-run-steps	81085d9bd5e67920435a4075d612d7e9f787eaaf
ec4bca6af18cac831359139ca1202cac970ccec3	require	workflow-plain-words	cfbadd1814b924aa3d49b8fa4d872eee45c375e9
73e663d7dc4356b5e65fea2fb092a64e80baa531	require	offers-removed-at	ec4bca6af18cac831359139ca1202cac970ccec3
dc2bbb4b1f6d07a09a370fe712f28d542bf0de70	require	solo-grants-offer-withdrawal	73e663d7dc4356b5e65fea2fb092a64e80baa531
b78dcce1fdc886820fb0d9e823632a3adf7d02e7	require	workflow-step-labels	dc2bbb4b1f6d07a09a370fe712f28d542bf0de70
d38ab8f20314cb1fc5021aa3f31b42453b4f6d17	require	workflow-runs-starter-index	b78dcce1fdc886820fb0d9e823632a3adf7d02e7
\.


--
-- Data for Name: events; Type: TABLE DATA; Schema: sqitch; Owner: postgres
--

COPY sqitch.events (event, change_id, change, project, note, requires, conflicts, tags, committed_at, committer_name, committer_email, planned_at, planner_name, planner_email) FROM stdin;
deploy	c9235c00bc368836d5323cd4b98cadfa673aa00e	users	registry	initial creation of users table and basic schema etc	{}	{}	{}	2026-12-31 15:12:02.746559+00	root	root@vm	2024-05-13 17:21:58+00	Chris Prather	chris@prather.org
deploy	2960f6c6a1df94ef7f1c75a036db14aefe121bc5	workflows	registry	add workflows\n\nWorkflows define a sequence of steps to be executed. We process each step and record the outcome in a workflow run.	{users}	{}	{}	2026-12-31 15:12:02.779443+00	root	root@vm	2024-05-13 17:30:35+00	Chris Prather	chris@prather.org
deploy	2abd1a15dc06e9db731062527f8541e8c79ffb6f	tenant-on-boarding	registry	create an onboarding workflow for tenants	{workflows,users}	{}	{}	2026-12-31 15:12:02.810354+00	root	root@vm	2024-05-20 21:00:32+00	Chris Prather	chris@prather.org
deploy	2f7ae3c1f6f41d31425a9ba8fa21f2e73560115c	schema-based-multitennancy	registry	add the tools to do the schema-based multi-tenancy	{tenant-on-boarding}	{}	{}	2026-12-31 15:12:02.839607+00	root	root@vm	2024-05-21 01:43:52+00	Chris Prather	chris@prather.org
deploy	5920ebcdc5fd6c9478af9fb1e435aedd26b5b5ce	events-and-sessions	registry	Add events and sessions to the system	{schema-based-multitennancy}	{}	{}	2026-12-31 15:12:02.875046+00	root	root@vm	2024-05-31 03:36:11+00	Chris Prather	chris.prather@tamarou.com
deploy	72bea40753b0250624322f67c9a64fe479f02df7	edit-template-workflow	registry	default workflow for editing templates	{}	{}	{}	2026-12-31 15:12:02.896414+00	root	root@vm	2025-02-11 23:59:19+00	Chris Prather	chris.prather@tamarou.com
deploy	daf665c0e9b4b1255a0cf09bb88e322f6609b59f	outcomes	registry	add outcome definitions	{}	{}	{}	2026-12-31 15:12:02.921081+00	root	root@vm	2025-02-21 06:45:47+00	Chris Prather	chris.prather@tamarou.com
deploy	c0bb268a4a0c27a97351166c95d50a5f6d73d0ae	summer-camp-module	registry	add summer-camp-module	{}	{}	{}	2026-12-31 15:12:02.957351+00	root	root@vm	2025-02-22 04:38:37+00	Chris Prather	chris.prather@tamarou.com
deploy	6d1c676dccf7787d99a54edd3ec556193ff0562d	fix-tenant-workflows	registry	Fix tenant workflows to include first_step	{schema-based-multitennancy}	{}	{}	2026-12-31 15:12:02.985487+00	root	root@vm	2025-03-22 18:57:13+00	Chris Prather	chris.prather@tamarou.com
deploy	4d1cce9dd15eadfe664b1a909c36f1afd6d943f2	program-types	registry	Add program types configuration system	{schema-based-multitennancy}	{}	{}	2026-12-31 15:12:03.01772+00	root	root@vm	2025-01-27 12:00:00+00	Claude	noreply@anthropic.com
deploy	ac009951a991475b6b82050987874c5e1562b227	enhanced-pricing-model	registry	Transform pricing to flexible pricing_plans with multiple tiers per session	{summer-camp-module}	{}	{}	2026-12-31 15:12:03.053123+00	root	root@vm	2025-01-27 12:30:00+00	Claude	noreply@anthropic.com
deploy	ca85da23e2f52eb6ef3b500530d301617d8d64d3	attendance-tracking	registry	Add attendance tracking infrastructure	{summer-camp-module,program-types}	{}	{}	2026-12-31 15:12:03.083925+00	root	root@vm	2025-01-27 13:00:00+00	Claude	noreply@anthropic.com
deploy	9478a08db15d08f6fae783493e14eb2348a478a4	waitlist-management	registry	Add waitlist functionality to enrollment system	{summer-camp-module,program-types}	{}	{}	2026-12-31 15:12:03.118697+00	root	root@vm	2025-01-27 13:30:00+00	Claude	noreply@anthropic.com
deploy	125881c219bfb9b9053e66b6b5fb5fdb720a1ee3	add-program-type-to-projects	registry	Add program type reference to projects	{program-types}	{}	{}	2026-12-31 15:12:03.149638+00	root	root@vm	2025-01-27 14:00:00+00	Claude	noreply@anthropic.com
deploy	b935f44f3eace95edc2fa318ed7de32c27e8ac1a	add-user-fields-for-family	registry	Add birth_date, user_type, grade fields to users	{users}	{}	{}	2026-12-31 15:12:03.183319+00	root	root@vm	2025-01-27 14:25:00+00	Claude	noreply@anthropic.com
deploy	7deaa9fb9f8f3d0309d635af087792c28525f78e	multi-child-data-model	registry	Add family_members table for multi-child support	{summer-camp-module,add-user-fields-for-family,program-types}	{}	{}	2026-12-31 15:12:03.224666+00	root	root@vm	2025-01-27 14:30:00+00	Claude	noreply@anthropic.com
deploy	815c14422aeab29c0c21415ea7e8927785a1c910	payments	registry	Add payments infrastructure for Stripe integration	{schema-based-multitennancy}	{}	{}	2026-12-31 15:12:03.256436+00	root	root@vm	2025-01-27 19:00:00+00	Claude	noreply@anthropic.com
deploy	eee70c0e408183c5d818fa1a6ce7e3b34d3b7cf6	add-payment-to-enrollments	registry	Add payment_id reference to enrollments table	{payments,summer-camp-module}	{}	{}	2026-12-31 15:12:03.285492+00	root	root@vm	2025-01-27 19:15:00+00	Claude	noreply@anthropic.com
deploy	acd808bf85b5a9d8971f598186ced619196ffd0e	notifications-and-preferences	registry	Add notifications and user preferences for attendance tracking	{attendance-tracking}	{}	{}	2026-12-31 15:12:03.319966+00	root	root@vm	2025-01-28 10:00:00+00	Claude	noreply@anthropic.com
deploy	5ce709b8eff5b3b920e7a675d78bee9dabd98367	parent-communication-system	registry	Add parent communication system with messages, recipients, and templates	{notifications-and-preferences}	{}	{}	2026-12-31 15:12:03.355975+00	root	root@vm	2025-01-28 11:00:00+00	Claude	noreply@anthropic.com
deploy	fbe73787977942423bb4d7ba5dd152c0c1551e38	performance-optimization	registry	Add database indexes and performance optimizations for production readiness	{parent-communication-system}	{}	{}	2026-12-31 15:12:03.404764+00	root	root@vm	2025-01-28 15:00:00+00	Claude	noreply@anthropic.com
deploy	d7d8aaecb2610865fd3801bb68ef57e474b29181	stripe-subscription-integration	registry	Add Stripe subscription integration for tenant billing	{enhanced-pricing-model}	{}	{}	2026-12-31 15:12:03.439715+00	root	root@vm	2025-01-28 16:00:00+00	Claude	noreply@anthropic.com
deploy	8eb88eeec3cb411430882061df8d5563af64ba1c	fix-multi-child-enrollments	registry	Fix multi-child enrollment constraints for cleaner architecture	{multi-child-data-model}	{}	{}	2026-12-31 15:12:03.476648+00	root	root@vm	2025-07-15 00:34:24+00	Chris Prather	chris.prather@tamarou.com
deploy	4883848eccc158220c9e751882d20ae963d71f52	flexible-enrollment-architecture	registry	Create flexible enrollment architecture supporting family, individual, group, and corporate students	{fix-multi-child-enrollments}	{}	{}	2026-12-31 15:12:03.507429+00	root	root@vm	2025-07-15 01:09:59+00	Chris Prather	chris.prather@tamarou.com
deploy	f6dbddd094284b0b7296c6e8258922882ae24b5d	remove-student-id-foreign-key	registry	Remove student_id foreign key constraint to support polymorphic student references	{flexible-enrollment-architecture}	{}	{}	2026-12-31 15:12:03.538286+00	root	root@vm	2025-07-15 01:28:59+00	Chris Prather	chris.prather@tamarou.com
deploy	ffe9a13ee38d1ffa2c706750718b34126adfe6e1	fix-waitlist-family-member-refs	registry	Fix waitlist student_id to reference family_members instead of users	{remove-student-id-foreign-key}	{}	{}	2026-12-31 15:12:03.564932+00	root	root@vm	2025-07-16 14:30:00+00	Claude	noreply@anthropic.com
deploy	3c3d83d65febc9de2fbce70f02fa01b5483736e8	fix-waitlist-reorder	registry	Fix waitlist position reordering to avoid unique constraint violations	{waitlist-management}	{}	{}	2026-12-31 15:12:03.594523+00	root	root@vm	2025-07-16 12:30:00+00	Claude	noreply@anthropic.com
deploy	300e4d9f1d6bafe1b45f937ea482260f3313760d	fix-waitlist-reorder-v2	registry	Improved waitlist position reordering to fully avoid constraint violations	{fix-waitlist-reorder}	{}	{}	2026-12-31 15:12:03.630633+00	root	root@vm	2025-07-16 22:50:00+00	Claude	noreply@anthropic.com
deploy	0903ffab54af2242711b1cb470a44753acf6c9d7	fix-waitlist-reorder-v3	registry	Remove problematic database trigger and handle position reordering in application code	{fix-waitlist-reorder-v2}	{}	{}	2026-12-31 15:12:03.66668+00	root	root@vm	2025-07-17 00:00:00+00	Claude	noreply@anthropic.com
deploy	acbd53f8d5ddfc205c3c1ca518ed92170803e32c	drop-transfer-business-rules	registry	Add drop and transfer business rules with admin approval workflow	{fix-multi-child-enrollments}	{}	{}	2026-12-31 15:12:03.703316+00	root	root@vm	2025-09-18 00:00:00+00	Claude	noreply@anthropic.com
deploy	41ae5ed8ebd0150b8a8c2987bdbfd98967252b18	remove-waitlist-position-constraint	registry	Remove unique constraint on waitlist position to allow status-based visibility	{fix-waitlist-reorder-v3}	{}	{}	2026-12-31 15:12:03.729096+00	root	root@vm	2025-09-21 00:00:00+00	Claude	noreply@anthropic.com
deploy	788f8edbabafb05aef3b90f4b634beb1aaab7b8b	installment-payment-schedules	registry	Add payment schedules and scheduled payments for installment processing	{payments}	{}	{}	2026-12-31 15:12:03.755365+00	root	root@vm	2025-09-23 03:35:05+00	Chris Prather	chris.prather@tamarou.com
deploy	2fc34cc17316d64ee48ef1c04e4d9c5e096b29ba	simplify-installment-schema-for-stripe	registry	Simplify database schema to use Stripe native scheduling and retry features	{installment-payment-schedules}	{}	{}	2026-12-31 15:12:03.787141+00	root	root@vm	2025-09-24 18:00:00+00	Claude	noreply@anthropic.com
deploy	f61a99336db06d9d07bd30abcf6e18e98d7609ac	unified-pricing-infrastructure	registry	Add unified tenant-to-tenant pricing infrastructure	{}	{}	{}	2026-12-31 15:12:03.830948+00	root	root@vm	2025-09-29 00:44:03+00	Chris Prather	chris.prather@tamarou.com
deploy	eb5973974d4f4c06b6e5a93c84b5a66bfcd8f342	consolidate-pricing-relationships	registry	Consolidate pricing relationships into unified model	{unified-pricing-infrastructure}	{}	{}	2026-12-31 15:12:03.872092+00	root	root@vm	2025-09-29 16:07:15+00	Chris Prather	chris.prather@tamarou.com
deploy	20f187ed4e2e4c35404fcb5f7d48df933cebfcd5	pricing-relationship-events	registry	Add event sourcing for pricing relationship audit trail	{consolidate-pricing-relationships}	{}	{}	2026-12-31 15:12:03.910519+00	root	root@vm	2025-09-29 19:55:59+00	Chris Prather	chris.prather@tamarou.com
deploy	5f3d84a4d2158ce0ffcfeabc5772970faca7c3d3	remove-pricing-plan-relationship-fields	registry	Remove obsolete target_tenant_id and offering_tenant_id from pricing_plans	{}	{}	{}	2026-12-31 15:12:03.947231+00	root	root@vm	2025-09-29 22:27:51+00	Chris Prather	chris.prather@tamarou.com
deploy	a2248de7c1f81778ea19e6f9bc5c94e806e21268	passwordless-auth	registry	Passwordless auth: passkeys, magic links, API keys	{users,schema-based-multitennancy}	{}	{}	2026-12-31 15:12:03.985343+00	root	root@vm	2026-03-25 00:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	afdf73989587e92e423e0b5f643361890a90a860	auth-notification-types	registry	Add auth notification types to notification_type enum	{notifications-and-preferences,passwordless-auth}	{}	{}	2026-12-31 15:12:04.009936+00	root	root@vm	2026-03-30 06:56:54+00	Chris Prather	chris.prather@tamarou.com
deploy	c0834addb5a970c41dc185be91f226cba562e013	tenant-domains	registry	Custom domain management for tenants	{notifications-and-preferences}	{}	{}	2026-12-31 15:12:04.034251+00	root	root@vm	2026-03-30 19:04:42+00	Chris Prather	chris.prather@tamarou.com
deploy	5656344b5447eb9e8d5b274f18d9fbfffa20f8d4	magic-link-verification	registry	Add verified_at column for two-step magic link flow	{passwordless-auth}	{}	{}	2026-12-31 15:12:04.062104+00	root	root@vm	2026-03-31 12:11:05+00	Chris Prather	chris.prather@tamarou.com
deploy	c3c7ae6599f4db30315a79d7021519f29dafa31d	waitlist-accepted-status	registry	Add accepted status to waitlist check constraint	{waitlist-management}	{}	{}	2026-12-31 15:12:04.090606+00	root	root@vm	2026-04-05 01:37:21+00	Chris Prather	chris.prather@tamarou.com
deploy	b1024a8fd0df88c3fd8a543fb5a09512b3fa1cfb	seed-registry-storefront	registry	Seed registry tenant storefront (empty stub, deployed to production)	{events-and-sessions}	{}	{}	2026-12-31 15:12:04.121558+00	root	root@vm	2026-04-07 13:42:30+00	Chris Prather	chris.prather@tamarou.com
deploy	0d0c296e547099f9f75884c8283a0077920abc8c	seed-registry-storefront-v2	registry	Seed registry tenant storefront with actual data	{seed-registry-storefront}	{}	{}	2026-12-31 15:12:04.160605+00	root	root@vm	2026-04-07 14:44:00+00	Chris Prather	chris.prather@tamarou.com
deploy	3c41efd35c15d993a9e2b9e7621c7f14de92649e	registry-landing-page-template	registry	Customize registry tenant landing page for Jordan's user journey	{seed-registry-storefront-v2}	{}	{}	2026-12-31 15:12:04.189268+00	root	root@vm	2026-04-11 00:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	730dfd28d76922a358dc3e5eaeb144725df7111e	fix-utf8-mojibake	registry	Delete DB templates with mojibake so app reimports fixed versions	{registry-landing-page-template}	{}	{}	2026-12-31 15:12:04.215498+00	root	root@vm	2026-04-11 12:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	4a34ed08664b5ae39f7caacd4f663285efb88267	update-registry-landing-copy	registry	Update registry landing page copy and 3x2 card grid	{fix-utf8-mojibake}	{}	{}	2026-12-31 15:12:04.245934+00	root	root@vm	2026-04-11 14:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	44c65bead55e0a35c5372aa2410a7fe5b3bf0e6b	program-publish-status	registry	Add status to projects and contact_person_id to locations for admin program setup	{summer-camp-module,tenant-domains}	{}	{}	2026-12-31 15:12:04.280009+00	root	root@vm	2026-04-19 00:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	c2d827c1542f2cf88b9769412919a1ee176147e7	enrollment-confirmation-notification-type	registry	Add enrollment_confirmation notification type	{auth-notification-types}	{}	{}	2026-12-31 15:12:04.302061+00	root	root@vm	2026-04-23 00:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	d8dd117aea69688b601f189b8a05f2cc9975b897	webhook-event-dedup	registry	Track processed Stripe webhook event IDs for deduplication	{payments}	{}	{}	2026-12-31 15:12:04.331485+00	root	root@vm	2026-06-01 00:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	bfb052f4957649f0ccf5c59096ee321a100f2886	enrollment-payment-dedup	registry	Unique index to make paid-enrollment finalization idempotent	{add-payment-to-enrollments}	{}	{}	2026-12-31 15:12:04.364779+00	root	root@vm	2026-06-01 01:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	e9ff0519934e4fcea62f4734c5b9d3b20c09ef4c	fix-attendance-student-id-fkey	registry	Remove student_id FK from attendance_records to allow polymorphic family_member references	{attendance-tracking}	{}	{}	2026-12-31 15:12:04.398753+00	root	root@vm	2026-06-08 00:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	3c299ff8324976d192be357e48699e64c975784f	fix-clone-schema-identifier-quoting	registry	Quote dest_schema consistently with quote_ident in clone_schema to support reserved-word schema names	{schema-based-multitennancy}	{}	{}	2026-12-31 15:12:04.437394+00	root	root@vm	2026-06-10 00:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	3207dcbdd391a3113f62367a901b0319137093bc	tenant-stripe-connect	registry	Add per-tenant Stripe Connect account and readiness flags for destination charges	{stripe-subscription-integration}	{}	{}	2026-12-31 15:12:04.46758+00	root	root@vm	2026-06-10 00:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	28e0bf2c6d92e23110f116d7ec4bd11d3a37c607	tenant-scoped-payments	registry	Move payment tables into tenant schemas and repoint enrollments.payment_id FK for tenant-local payment isolation	{payments,installment-payment-schedules,add-payment-to-enrollments,enrollment-payment-dedup,tenant-stripe-connect}	{}	{}	2026-12-31 15:12:04.510613+00	root	root@vm	2026-06-10 00:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	28d74506683168469a7f47f7ba0500804400ebeb	seed-free-platform-plan	registry	Seed platform-scope Free (0%) fallback plan	{unified-pricing-infrastructure}	{}	{}	2026-12-31 15:12:04.532113+00	root	root@vm	2026-06-13 00:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	ab661862f6c5f4126610587fd3e7da46123c2f04	create-default-pricing-relationships	registry	Create active platform relationships so tenant plans are selectable	{remove-pricing-plan-relationship-fields,unified-pricing-infrastructure,seed-free-platform-plan}	{}	{}	2026-12-31 15:12:04.562032+00	root	root@vm	2026-06-13 00:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	a3a7d4de067885cf24f3b965cee829661b4e7c63	tenant-platform-pricing-plan	registry	Add tenants.platform_pricing_plan_id FK and backfill existing tenants	{create-default-pricing-relationships}	{}	{}	2026-12-31 15:12:04.595756+00	root	root@vm	2026-06-16 00:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	4f5c0e1ad6352f2a79bd35ab6532bea463f381dc	refund-application-fee-config	registry	Declare refund_application_fee on seeded platform + tenant plans	{seed-free-platform-plan}	{}	{}	2026-12-31 15:12:04.622045+00	root	root@vm	2026-07-03 23:09:47+00	Chris Prather	chris.prather@tamarou.com
deploy	f2e5326eff1970535911be0d1222e035d521c000	suspend-rateless-tenant-plans	registry	Stop offering tenant plans with no resolvable revenue-share rate	{create-default-pricing-relationships}	{}	{}	2026-12-31 15:12:04.655901+00	root	root@vm	2026-08-03 23:18:43+00	Chris Prather	chris.prather@tamarou.com
deploy	0efcbdec112780d02871150d379f0e2b07264241	pricing-plans-amount-cents	registry	Store pricing_plans money as integer cents; the rate lives only in pricing_configuration	{suspend-rateless-tenant-plans}	{}	{}	2026-12-31 15:12:04.689842+00	root	root@vm	2026-08-06 00:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	d685f3eb74071b32ce295c7722ef57a33c66f5d5	payments-amount-cents	registry	Store payments and payment_items money as integer cents	{pricing-plans-amount-cents}	{}	{}	2026-12-31 15:12:04.735221+00	root	root@vm	2026-08-06 12:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	723b2c3e0164207d1f004b5584857c3f892cb0cc	schedule-amounts-cents	registry	Store installment schedule money as integer cents	{payments-amount-cents}	{}	{}	2026-12-31 15:12:04.770556+00	root	root@vm	2026-08-06 13:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	7299cb40a004b6904fadeecd2da45cb01f18da03	refund-amounts-cents	registry	Store refund money as integer cents	{schedule-amounts-cents}	{}	{}	2026-12-31 15:12:04.805561+00	root	root@vm	2026-08-06 14:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	1e944e76794f6455bcc241ac32a0cf7ad80786f0	drop-installment-schedules	registry	Drop the installment schedule tables from registry and every tenant schema	{schedule-amounts-cents,tenant-scoped-payments}	{}	{}	2026-12-31 15:12:04.847661+00	root	root@vm	2026-08-13 13:50:16+00	Chris Prather	chris.prather@tamarou.com
deploy	124e93eb6de0fd73c5506f9d21d246c748f42f60	retire-registry-plus-plan	registry	Stop offering the seeded Registry Plus hybrid plan	{suspend-rateless-tenant-plans}	{}	{}	2026-12-31 15:12:04.884403+00	root	root@vm	2026-08-13 14:37:13+00	Chris Prather	chris.prather@tamarou.com
deploy	51493d6426abe6800146664a09dd14c4845ef24c	webhook-events-processed-at	registry	Add processed_at to registry.webhook_events for received-to-processed latency	{webhook-event-dedup}	{}	{}	2026-12-31 15:12:04.914618+00	root	root@vm	2026-08-15 14:37:28+00	Chris Prather	chris.prather@tamarou.com
deploy	38dbe5f9ef7655079f93ab63a547b6ae7ea6c022	payments-typed-obligation	registry	Typed columns for the capacity-refund obligation, and a CHECK on payments.status	{refund-amounts-cents}	{}	{}	2026-12-31 15:12:04.967469+00	root	root@vm	2026-08-22 23:30:00+00	Chris Prather	chris.prather@tamarou.com
deploy	cd225459045762634487962815fd105ace1caf30	enrollment-reenrol-after-drop	registry	A cancelled enrollment stops occupying its seat, so a dropped child can re-join	{flexible-enrollment-architecture}	{}	{}	2026-12-31 15:12:05.013665+00	root	root@vm	2026-08-26 22:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	4f4968a7059d18a3163416e0754cd69981058282	set-launch-revenue-share-rate	registry	Move the offered revenue-share plan to the launch rate and mark it as the launch plan	{retire-registry-plus-plan}	{}	{}	2026-12-31 15:12:05.052439+00	root	root@vm	2026-09-04 14:50:00+00	Chris Prather	chris.prather@tamarou.com
deploy	49f1934e333630282a31ceaf6eeb71898b27d9c5	seed-tier-pricing-options	registry	Put the Solo/Studio/Empire tier model into the plans the signup page renders	{set-launch-revenue-share-rate}	{}	{}	2026-12-31 15:12:05.089609+00	root	root@vm	2026-09-04 16:05:00+00	Chris Prather	chris.prather@tamarou.com
deploy	0f7d16835c8b41ad227ab66d68c36003de68fc21	clear-template-import-stamps	registry	Drop stamps computed from bytes so the fixed character-based import re-stamps every row	{seed-tier-pricing-options}	{}	{}	2026-12-31 15:12:05.135222+00	root	root@vm	2026-09-13 21:15:00+00	Chris Prather	chris.prather@tamarou.com
deploy	20680f8b72d460b535289c226047d46b15a1a499	tenant-slug-lowercase	registry	Tenant slugs must be lowercase: clone_schema case-folds an unquoted dest_schema	{clear-template-import-stamps}	{}	{}	2026-12-31 15:12:05.177115+00	root	root@vm	2026-09-14 04:05:00+00	Chris Prather	chris.prather@tamarou.com
deploy	a7040f956947ab1eaa9b1eb52dac77c768d24082	session-waitlist-toggle	registry	A session can turn its waitlist off, so a full one is simply full	{tenant-slug-lowercase}	{}	{}	2026-12-31 15:12:05.229268+00	root	root@vm	2026-09-24 12:10:00+00	Chris Prather	chris.prather@tamarou.com
deploy	2a46bba61658475c68afeeaf8a8333220197df38	pricing-plan-versions	registry	Pricing plans become append-only versions, and a charge records the version it used	{session-waitlist-toggle}	{}	{}	2026-12-31 15:12:05.293584+00	root	root@vm	2026-09-26 19:20:00+00	Chris Prather	chris.prather@tamarou.com
deploy	e5488490cd4c51eeff34b23533b1a576214ba3dc	user-deactivation	registry	A departed staff member can be deactivated, which revokes every way in	{pricing-plan-versions}	{}	{}	2026-12-31 15:12:05.336132+00	root	root@vm	2026-09-27 15:30:00+00	Chris Prather	chris.prather@tamarou.com
deploy	3b44ac15d9b45f35b00f7fdcb7bc0455f131f2de	tenant-signup-drop-plan-page	registry	Signup stops asking which plan: everyone starts on the one tier that is on sale	{user-deactivation}	{}	{}	2026-12-31 15:12:05.369351+00	root	root@vm	2026-09-28 17:45:00+00	Chris Prather	chris.prather@tamarou.com
deploy	5f054736a12b03dd860447d9c5aa4354124fa7fc	tenant-created-from-ip	registry	Record which address provisioned a tenant, so the clone cost can be bounded	{tenant-signup-drop-plan-page}	{}	{}	2026-12-31 15:12:05.414446+00	root	root@vm	2026-09-28 23:20:00+00	Chris Prather	chris.prather@tamarou.com
deploy	a985ade9d594ea8f7f23d090f87782247ab35b1a	instalments-declared-in-configuration	registry	An instalment offer becomes a declared shape rather than a boolean and a count	{tenant-created-from-ip}	{}	{}	2026-12-31 15:12:05.452414+00	root	root@vm	2026-09-29 17:55:00+00	Chris Prather	chris.prather@tamarou.com
deploy	8b18333bb7b02f9e0b7b8bd9a06119c2bdae7f29	payments-carry-instalments	registry	A payment can be one instalment of several, recorded at enrolment rather than derived from Stripe	{instalments-declared-in-configuration}	{}	{}	2026-12-31 15:12:05.498215+00	root	root@vm	2026-09-29 19:40:00+00	Chris Prather	chris.prather@tamarou.com
deploy	482b7ffee557fb56a318a238cad5bfa863c3ebd3	platform-settings	registry	Platform configuration Alex can see and change without a deploy	{payments-carry-instalments}	{}	{}	2026-12-31 15:12:05.548048+00	root	root@vm	2026-09-30 15:45:00+00	Chris Prather	chris.prather@tamarou.com
deploy	0b109058cb119603bba20014e1c322f8cdbb41bd	magic-link-expiry-one-hour	registry	A magic link lasts an hour rather than a day	{platform-settings}	{}	{}	2026-12-31 15:12:05.590445+00	root	root@vm	2026-10-03 00:30:00+00	Chris Prather	chris.prather@tamarou.com
deploy	9226348ab8a8de0a5d645aab5a60e085d9e5603e	payments-record-platform-fee	registry	Record what the platform took on a charge, and the plan version it took it under	{magic-link-expiry-one-hour}	{}	{}	2026-12-31 15:12:05.636279+00	root	root@vm	2026-10-05 18:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	36339a19600bb0603d8b549e379a84d2f4c31770	waitlist-joined-notification-type	registry	A parent who joins a waitlist gets it in writing	{payments-record-platform-fee}	{}	{}	2026-12-31 15:12:05.666789+00	root	root@vm	2026-10-08 17:30:00+00	Chris Prather	chris.prather@tamarou.com
deploy	4b26e805ef3f76017e8e2f48bb26f096032c5544	domain-notification-types	registry	A tenant hears the outcome of domain verification	{waitlist-joined-notification-type}	{}	{}	2026-12-31 15:12:05.698056+00	root	root@vm	2026-10-10 14:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	003b7c0f8200f5fd1ec223e09741654ae9662a4a	send-cap-setting	registry	The unverified-tenant send cap is a row Alex can change	{domain-notification-types}	{}	{}	2026-12-31 15:12:05.730371+00	root	root@vm	2026-10-10 19:30:00+00	Chris Prather	chris.prather@tamarou.com
deploy	9d8ffe01420a63c9d947f43cfd750757da3dcb62	workflow-step-label	registry	A workflow step has a name a person can read, beside the note for developers	{send-cap-setting}	{}	{}	2026-12-31 15:12:05.768289+00	root	root@vm	2026-10-13 16:10:00+00	Chris Prather	chris.prather@tamarou.com
deploy	61e86b5860902410a8a28e1a212b299689d11a00	collapse-platform-tenant	registry	The platform is one tenant row: the all-zeros row, slug registry	{workflow-step-label}	{}	{}	2026-12-31 15:12:05.810724+00	root	root@vm	2026-11-23 12:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	f4e3c4f22d425732fcbe9751b2cc4f11b83c9b0a	tenant-users-role	registry	A membership carries its own role, so authority is read per tenant	{collapse-platform-tenant}	{}	{}	2026-12-31 15:12:05.860969+00	root	root@vm	2026-11-23 18:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	b6a2f0778c5f1b8c4f45841129ee9a2d52a1e91a	platform-tenant-unlinks-solo	registry	The platform takes no share of its own sales	{tenant-users-role}	{}	{}	2026-12-31 15:12:05.897387+00	root	root@vm	2026-11-23 20:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	ca6fec4debbcbf8af172ae04d882036c4b0d132a	operator-right	registry	The platform tenant holds the operator right as seeded data	{platform-tenant-unlinks-solo}	{}	{}	2026-12-31 15:12:05.928665+00	root	root@vm	2026-11-23 22:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	98439380cc75400ca65bc48ee27e7f19a20981df	waitlist-offer-notification-types	registry	A parent who opted in hears about a waitlist offer and its expiry	{operator-right}	{}	{}	2026-12-31 15:12:05.953262+00	root	root@vm	2026-11-23 23:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	bea3ff7c2f9ee2383a93a41094664bc77bc8e1d7	tenant-stripe-account-unique	registry	A Stripe account id belongs to one tenant at most	{waitlist-offer-notification-types}	{}	{}	2026-12-31 15:12:05.98534+00	root	root@vm	2026-11-24 00:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	e8b8d42aaf2238ce300b9a8934a881ddf24eeeb1	webhook-events-connect-payload	registry	Store refund, dispute and customer events from the Connect endpoint for later	{tenant-stripe-account-unique}	{}	{}	2026-12-31 15:12:06.013249+00	root	root@vm	2026-11-24 01:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	a672b8f94e5d63882b800757856c05f9cd461fec	pricing-plan-rate-check	registry	A plan rate written in SQL is held to the rule PricingPlan->create enforces	{webhook-events-connect-payload}	{}	{}	2026-12-31 15:12:06.04335+00	root	root@vm	2026-11-24 02:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	47c63377bec3e8cbec9e1027d6b00ebefef03401	payments-platform-fee-refunded	registry	Record how much of the platform fee Stripe reports refunded	{pricing-plan-rate-check}	{}	{}	2026-12-31 15:12:06.078609+00	root	root@vm	2026-11-24 03:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	25b283927f9405f30b299027f21e58d81f242400	tenant-plan-has-rate	registry	A tenant links only to a platform plan that carries a rate	{payments-platform-fee-refunded}	{}	{}	2026-12-31 15:12:06.11852+00	root	root@vm	2026-11-24 03:30:00+00	Chris Prather	chris.prather@tamarou.com
deploy	b1afd3dadcbc64642cf1280bb90f683e3aa7e214	priceops-offer-versions	registry	Resources and offers with append-only versions, immutable once published	{tenant-plan-has-rate}	{}	{}	2026-12-31 15:12:06.170292+00	root	root@vm	2026-11-24 04:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	4693a092868c7a89538d03a8d72be9ba8a383922	priceops-offer-policies	registry	Offer versions carry price, units, payment plans, policies and conditions as data	{priceops-offer-versions}	{}	{}	2026-12-31 15:12:06.205598+00	root	root@vm	2026-11-24 05:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	9c29b9f3efcea6df803676964f375f39e1b2f9cb	priceops-entitlements	registry	Entitlements record holder, payer, stamped offer version and plan, and in-effect period	{priceops-offer-policies}	{}	{}	2026-12-31 15:12:06.24355+00	root	root@vm	2026-11-24 06:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	44af8b065e0e4213dd2658b391307be392b6330a	priceops-entitlement-one-phase	registry	One schedule phase of an offer in effect at a time per holder, by exclusion constraint	{priceops-entitlements}	{}	{}	2026-12-31 15:12:06.321641+00	root	root@vm	2026-11-24 07:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	7aa55c6bc7e28c6e05f161d2c4b9a0297c54b97c	priceops-entitlement-units	registry	A discrete entitlement holds named units of a finite resource, never past its capacity	{priceops-entitlement-one-phase}	{}	{}	2026-12-31 15:12:06.358932+00	root	root@vm	2026-11-24 07:30:00+00	Chris Prather	chris.prather@tamarou.com
deploy	f9f623bf03447c600f457a7eda26623fe0261165	priceops-entitlement-lifecycle	registry	An entitlement is active or ended once, with when and why, and links to the payment that created it	{priceops-entitlement-units}	{}	{}	2026-12-31 15:12:06.392844+00	root	root@vm	2026-11-24 08:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	f4bafd47b218c3ced235d8f4d268ac6f97e74a11	bootstrap-platform-offers	registry	The bootstrap seeds Solo v1 and the platform's offers to itself, with registry's entitlements	{priceops-entitlement-lifecycle}	{}	{}	2026-12-31 15:12:06.443913+00	root	root@vm	2026-11-24 08:30:00+00	Chris Prather	chris.prather@tamarou.com
deploy	c10baef3750b3cb270c857057a98d09391b041a9	priceops-occurrence-resources	registry	An occurrence is its own finite resource, and a class offer covers its class's occurrences	{bootstrap-platform-offers}	{}	{}	2026-12-31 15:12:06.48718+00	root	root@vm	2026-11-24 09:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	bc3408ec460bb93f449568284cc0d84a5f9e9ab5	operator-right-entitlement	registry	The platform holds the operator right as an entitlement, and the interim table goes	{priceops-occurrence-resources}	{}	{}	2026-12-31 15:12:06.5254+00	root	root@vm	2026-11-24 09:30:00+00	Chris Prather	chris.prather@tamarou.com
deploy	c12f623ddfbb54d4c55ae4ec2866f0df51b710ca	self-offer-guard	registry	Only the platform tenant may hold the platform's offers to itself (holder_is_offerer)	{operator-right-entitlement}	{}	{}	2026-12-31 15:12:06.556734+00	root	root@vm	2026-11-24 10:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	4b0a66a2145016179573b21f17579912018052d5	platform-entitlement-one-in-effect	registry	A tenant holds one active platform entitlement to payment processing at a time	{self-offer-guard}	{}	{}	2026-12-31 15:12:06.590282+00	root	root@vm	2026-11-24 11:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	53fbbe230350dec54c28791a4e837b9f7cd8f792	platform-entitlement-replaces-plan-link	registry	A tenant's platform fee comes from its platform entitlement, and the plan link is dropped	{platform-entitlement-one-in-effect}	{}	{}	2026-12-31 15:12:06.640577+00	root	root@vm	2026-11-24 12:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	c64592d9d2dde57f3eec4c6ebbb3659cb063743b	offer-publishing-adds-percentage-of-sales	registry	offer-publishing gains a percentage-of-sales payment step; the stored workflow is cleared so import rebuilds it	{platform-entitlement-replaces-plan-link}	{}	{}	2026-12-31 15:12:06.671544+00	root	root@vm	2026-11-24 13:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	f0a4f55ba657aa26ca574bf9ba40872cf441059f	offer-publishing-adds-use-policy	registry	offer-publishing asks for a use policy, so the stored workflow is rebuilt from YAML	{offer-publishing-adds-percentage-of-sales}	{}	{}	2026-12-31 15:12:06.69673+00	root	root@vm	2026-11-24 14:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	62388102bfbedfdd7640f8b026241a36b5f57ab5	offer-publishing-adds-resource-step	registry	offer-publishing starts at a resource step, so the stored workflow is cleared for re-import	{offer-publishing-adds-use-policy}	{}	{}	2026-12-31 15:12:06.728372+00	root	root@vm	2026-11-24 15:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	73a3d860a6912b73de7c53a9a01b84d88cb98c6f	offer-publishing-adds-refund-policy	registry	offer-publishing asks for a refund policy at its own step, so the stored workflow is rebuilt from YAML	{offer-publishing-adds-resource-step}	{}	{}	2026-12-31 15:12:06.753477+00	root	root@vm	2026-11-24 16:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	d8a9b842a07bd75be465900ed0d5bb00f05a2fde	offer-publishing-adds-change-policy	registry	offer-publishing asks for a change policy, so the stored workflow is rebuilt from YAML	{offer-publishing-adds-refund-policy}	{}	{}	2026-12-31 15:12:06.785278+00	root	root@vm	2026-11-24 17:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	48de20285d571433867e32335386b105696fba0e	offer-publishing-adds-expiry-policy	registry	offer-publishing asks for an expiry policy, so the stored workflow is rebuilt from YAML	{offer-publishing-adds-change-policy}	{}	{}	2026-12-31 15:12:06.815087+00	root	root@vm	2026-11-24 18:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	49a28efbfc9b2d28e6e167b3c4e60a7d416badfc	platform-offer-to-tenants-guard	registry	Registry always keeps a current platform offer to tenants, checked at commit	{offer-publishing-adds-expiry-policy}	{}	{}	2026-12-31 15:12:06.844612+00	root	root@vm	2026-11-24 19:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	cd855e623cbb9cf7e60b1c5d2e3d6a15a6e5d864	platform-offer-resource-keeps-name	registry	The resource a current platform offer to tenants is for keeps its name	{platform-offer-to-tenants-guard}	{}	{}	2026-12-31 15:12:06.87093+00	root	root@vm	2026-11-24 20:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	8ad790e56f462911d4768cd91c094d64343c1e8e	payments-offer-version-stamp	registry	A payment is stamped with the offer version it was sold under, fixed once set	{platform-offer-resource-keeps-name}	{}	{}	2026-12-31 15:12:06.902295+00	root	root@vm	2026-11-24 21:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	abddbe52ed4533f4efc0bb4423aec799763ee573	drop-pricing-relationships	registry	Drop pricing_relationships, its event log and view, and billing_periods from registry and every tenant schema	{payments-offer-version-stamp}	{}	{}	2026-12-31 15:12:06.935359+00	root	root@vm	2026-11-24 22:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	9ec6474834d9d6fc8e43ac0f336626e4d837c222	remove-free-platform-plan	registry	The platform Free plan goes: absence is not zero, so no tenant falls back to 0%	{drop-pricing-relationships}	{}	{}	2026-12-31 15:12:06.96793+00	root	root@vm	2026-11-24 23:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	4c1f74488040d08e3d9e72887d056cd5ab60c65f	entitlement-uses	registry	Marking attendance records one use of the entitlement held for that occurrence, with who and when	{remove-free-platform-plan}	{}	{}	2026-12-31 15:12:07.005111+00	root	root@vm	2026-11-25 00:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	7f159e1fb1795c0da3731556dc2c8c4ffe5d4f33	holds-placed-at	registry	A hold records when it was placed, so a charge can extend it by its own length	{entitlement-uses}	{}	{}	2026-12-31 15:12:07.035848+00	root	root@vm	2026-11-25 01:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	f0fed98016186cb02bfc0481f9e5360d9c621332	entitlement-refunds-per-entitlement	registry	A Stripe refund is recorded once per entitlement, so one refund can be shared among a payment's entitlements	{holds-placed-at}	{}	{}	2026-12-31 15:12:07.06986+00	root	root@vm	2026-11-25 02:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	2860defe903d61948ef856ce7a5bdd386dcdbda0	retire-unpublished-platform-plans	registry	Studio, Empire, Registry Plus and Standard stop being platform plans: Solo is the one offer	{entitlement-refunds-per-entitlement}	{}	{}	2026-12-31 15:12:07.109207+00	root	root@vm	2026-11-25 03:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	c210cfe77ab168e5efbd5bcd0dcff7bf4d2bc4a6	holds-lifetime	registry	A hold records its placed lifetime, so a charge extends it once and never past twice that	{retire-unpublished-platform-plans}	{}	{}	2026-12-31 15:12:07.139454+00	root	root@vm	2026-11-25 04:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	140a3f0a370b0c376d380c3f46afbb1443facee7	retire-launch-rate-marker	registry	No metadata marker names the plan the platform sells: the quote reads its current published Solo version	{holds-lifetime}	{}	{}	2026-12-31 15:12:07.166199+00	root	root@vm	2026-11-25 05:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	fea14fe6fc7f251f8bdf86a66fb4345a7b7fbbbf	entitlement-stripe-move-adds-dispute-step	registry	entitlement-stripe-move gains its apply-dispute step: the stored workflow is cleared so import rebuilds it	{retire-launch-rate-marker}	{}	{}	2026-12-31 15:12:07.191888+00	root	root@vm	2026-11-25 06:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	67fc57895824976451550fb437a642ca0f07a778	drop-tenant-billing-columns	registry	The platform no longer bills tenants by subscription, so the tenants billing columns go	{entitlement-stripe-move-adds-dispute-step}	{}	{}	2026-12-31 15:12:07.227037+00	root	root@vm	2026-11-25 07:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	ad67f3eca9776f5999c39c65df263fdbf4724adb	workflow-roles-data	registry	Who may run a workflow is stored on its row as roles or the public mark, in registry and every tenant schema	{drop-tenant-billing-columns}	{}	{}	2026-12-31 15:12:07.264539+00	root	root@vm	2026-11-25 08:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	dbbc9c8c85556862d3742c17b98211058384d8d9	attendance-check-drops-schedule-next	registry	The attendance check queues its own next run, so the no-op schedule-next step leaves every stored attendance-check workflow	{workflow-roles-data}	{}	{}	2026-12-31 15:12:07.297844+00	root	root@vm	2026-11-25 09:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	ad814aaf80548100a79610c9aa3d848555116901	offer-version-resource-set	registry	An offer version may buy a set of resources, frozen at publish, in registry and every tenant schema	{attendance-check-drops-schedule-next}	{}	{}	2026-12-31 15:12:07.336556+00	root	root@vm	2026-11-25 10:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	ac0e104c608ea826e424a905464b7fb7bbf5f66a	workflow-run-entitlements	registry	The right to run a workflow is an entitlement from registry: registry holds one per workflow; one in effect per holder and workflow	{offer-version-resource-set}	{}	{}	2026-12-31 15:12:07.37451+00	root	root@vm	2026-11-25 11:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	c4577f9ed002d22ef252cde75c41fef3d61212e0	location-time-zone	registry	Each location records its IANA time zone, so an occurrence reads its local start and date there	{workflow-run-entitlements}	{}	{}	2026-12-31 15:12:07.426306+00	root	root@vm	2026-11-25 12:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	555dfe51268290f1d67b6a9afd2bc657dc3a6e48	entitlement-terms-version	registry	Each entitlement records the /terms version its booker agreed to, set only at insert, in registry and every tenant schema	{location-time-zone}	{}	{}	2026-12-31 15:12:07.46385+00	root	root@vm	2026-11-25 13:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	d37b390cab22dfc0184121debf99110ed1c70e53	solo-grants-workflow-set	registry	Solo v2 supersedes the unheld v1 on its terms; its stored set grants payment processing and every shipped workflow's run right	{entitlement-terms-version}	{}	{}	2026-12-31 15:12:07.507499+00	root	root@vm	2026-11-26 00:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	e457e55538adbe6fca95c5612401000fa7b33f50	registry-run-right-at-import	registry	registry holds the run right to each workflow imported into it, at import, and to any imported since workflow-run-entitlements	{solo-grants-workflow-set}	{}	{}	2026-12-31 15:12:07.536848+00	root	root@vm	2026-11-26 12:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	7ff2f2f6f557429c874e03b97ba70a6832c0d2f0	template-editor-admin-only	registry	Every stored template-editor workflow is admin only, as its YAML declares: saved template text runs as Perl on the server	{registry-run-right-at-import}	{}	{}	2026-12-31 15:12:07.560866+00	root	root@vm	2026-11-26 22:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	f6d351ef0625ac816b0c5c8af9e8c114f47a8a80	solo-grants-session-workflows	registry	Solo v3 lists v2's set plus the four session workflows' run rights; each active v2 holder moves onto it on identical terms	{template-editor-admin-only}	{}	{}	2026-12-31 15:12:07.60158+00	root	root@vm	2026-11-27 12:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	3a2b3f6f7c975fad6bd6ebf6cf6f1a29d9126bf3	session-resources	registry	A session is one finite resource whose days are its events; a finite resource may keep a queue waitlist, in registry and every tenant schema	{solo-grants-session-workflows}	{}	{}	2026-12-31 15:12:07.632747+00	root	root@vm	2026-11-27 12:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	1fc697a1697ca1691fd16713ed3f44f3c69bdb7d	priceops-session-vocabulary	registry	Offer versions declare approval, change targets and price difference, make-ups, missed payment, and the sibling (offer_ids?) and early-bird conditions; the singular sibling shape is retired	{session-resources}	{}	{}	2026-12-31 15:12:07.668257+00	root	root@vm	2026-11-27 12:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	ef54a8998315efad90d1d17e28655804ae89c02d	entitlement-past-due-and-transfer	registry	An entitlement can be past due (a flag), end unpaid or transferred, link the one it was transferred from; payments name their entitlement	{priceops-session-vocabulary}	{}	{}	2026-12-31 15:12:07.70651+00	root	root@vm	2026-11-27 13:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	92b24fc832c751c3e379f8f5ee39b197ef0e003a	entitlement-uses-per-day	registry	A use is a present or absent mark of one day, an occurrence's event or a session's day, in registry and every tenant schema; an absence may link its make-up credit	{entitlement-past-due-and-transfer}	{}	{}	2026-12-31 15:12:07.73682+00	root	root@vm	2026-11-27 14:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	f1efe1aba6ecc1aeceff4dd1c3d00a01390fe10a	waitlist-entries	registry	A session resource's waitlist is a first-come queue of children, in registry and every tenant schema	{entitlement-uses-per-day}	{}	{}	2026-12-31 15:12:07.773403+00	root	root@vm	2026-11-27 15:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	289d691cfe2233b10e76ddb5da8855573e65716a	instalment-payment-plans	registry	Instalments are a payment plan kind (count, cadence, optional surcharge); a version offering them is published only with a missed_payment policy, in registry and every tenant schema	{waitlist-entries}	{}	{}	2026-12-31 15:12:07.810043+00	root	root@vm	2026-11-27 16:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	4bacd8baf5a866d87fc5edf3508822d0803d7b8b	entitlement-requests	registry	A refund or change whose policy needs approval is a request an admin decides once, in registry and every tenant schema	{instalment-payment-plans}	{}	{}	2026-12-31 15:12:07.863295+00	root	root@vm	2026-11-27 17:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	11e424ad0d774c0125663cc2fce23c808ce35330	parallel-session-days	registry	Two sessions of one program may share a location and start: session days are unique per session and instant, other events per program, location and time, in registry and every tenant schema	{entitlement-requests}	{}	{}	2026-12-31 15:12:07.907028+00	root	root@vm	2026-11-27 17:30:00+00	Chris Prather	chris.prather@tamarou.com
deploy	8e9e120f4debf9b877d91a67333f4ef3cb1d0c8c	offer-publishing-asks-approval	registry	offer-publishing and in-studio-class-setup ask for approval, change targets, price difference and make-ups; registry's stored copies are cleared so import rebuilds them	{parallel-session-days}	{}	{}	2026-12-31 15:12:07.94429+00	root	root@vm	2026-11-27 18:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	952cbce5312b577296dd089916345a46f0931db9	payments-status-adds-cancelled	registry	A payment can be cancelled: an instalment row nothing will bill once its schedule is cancelled, in registry and every tenant schema	{offer-publishing-asks-approval}	{}	{}	2026-12-31 15:12:07.982507+00	root	root@vm	2026-11-28 12:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	e79111c004df75507ff3bed5723c92c2c8671c34	entitlement-change-adds-destination	registry	A change picks its destination in its own step: the stored entitlement-change workflow is cleared so import rebuilds it, in registry only	{payments-status-adds-cancelled}	{}	{}	2026-12-31 15:12:08.019672+00	root	root@vm	2026-11-29 12:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	97e97bc5542edc8e579815ba2484a8f846dba134	entitlement-refunds-name-their-payment	registry	A refund recorded against an entitlement names the payment it returned money on, in registry and every tenant schema	{entitlement-change-adds-destination}	{}	{}	2026-12-31 15:12:08.052397+00	root	root@vm	2026-11-30 12:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	4c8036a9097644286bc68e1f959b9c8c728a37fd	entitlement-change-adds-decide	registry	A change decides its price difference in its own step: the stored entitlement-change workflow is cleared so import rebuilds it, in registry only	{entitlement-refunds-name-their-payment}	{}	{}	2026-12-31 15:12:08.078849+00	root	root@vm	2026-11-30 13:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	de5b5e62828dee6a159079ae35348ad77499b948	entitlement-refund-adds-approval	registry	A refund whose policy needs approval waits for an admin: the stored entitlement-refund workflow is cleared so import rebuilds it, in registry only	{entitlement-change-adds-decide}	{}	{}	2026-12-31 15:12:08.107765+00	root	root@vm	2026-11-30 13:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	d6d73ab91539a193b53ded6e0bf0d2dc9c713f35	entitlement-requests-adds-moot	registry	A request whose booking ended or whose run finished before an admin decided becomes moot, in registry and every tenant schema	{entitlement-refund-adds-approval}	{}	{}	2026-12-31 15:12:08.14325+00	root	root@vm	2026-11-30 14:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	056653080f1b04181cdfee3fa655deeff7ad3169	entitlement-change-adds-approval	registry	A change whose policy needs approval waits for an admin: the stored entitlement-change workflow is cleared so import rebuilds it, in registry only	{entitlement-requests-adds-moot}	{}	{}	2026-12-31 15:12:08.172712+00	root	root@vm	2026-11-30 15:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	c60d49da268b19878952e993d87a8d1991c85787	waitlist-offer-lapse-notification-types	registry	The queue's offer and its lapse are their own notification types, apart from the old model's	{entitlement-change-adds-approval}	{}	{}	2026-12-31 15:12:08.200106+00	root	root@vm	2026-12-03 19:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	d06db825aac19d0762b5f6e9eff73d309b754e26	entitlement-uses-credit-only-absent	registry	Only an absence may name the make-up credit it earned, in registry and every tenant schema	{waitlist-offer-lapse-notification-types}	{}	{}	2026-12-31 15:12:08.230815+00	root	root@vm	2026-12-04 01:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	2b50cbd67355a3f1d1d7fae7a6dd8040e7551e03	entitlement-expired-can-be-refunded	registry	A booking that expired may still be refunded or lose a dispute, keeping its period, in registry and every tenant schema	{entitlement-uses-credit-only-absent}	{}	{}	2026-12-31 15:12:08.259653+00	root	root@vm	2026-12-04 03:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	c2dfc929adf63935b809f0c6ac8bdefc04bce97a	retire-old-workflows	registry	The old camp, pricing-plan, session and drop/transfer workflows go from registry and every tenant; Solo v4 lists none of their run rights and each v3 holder moves onto it on identical terms	{entitlement-expired-can-be-refunded}	{}	{}	2026-12-31 15:12:08.307573+00	root	root@vm	2026-12-05 01:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	9dbabc5082f6a7e54dc48f2460aa11eecd042641	drop-old-after-school-tables	registry	The old enrollment, session, waitlist, attendance, drop/transfer, payment-item and pricing-plan tables go from registry and every tenant schema, with their triggers and the waitlist position function	{retire-old-workflows}	{}	{}	2026-12-31 15:12:08.373442+00	root	root@vm	2026-12-05 02:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	9bc75ef2baeba13707247aef39ca14a245743584	retire-registry-storefront-session	registry	Registry's tiny-art-empire storefront project and its registration event go, and registry's program types lose the unused enrollment_rules and default_price keys	{drop-old-after-school-tables}	{}	{}	2026-12-31 15:12:08.411643+00	root	root@vm	2026-12-05 03:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	7396b946e071e10c1b0cf8f3420557f0b0f0db0d	signup-limit-settings	registry	A platform setting Alex can change without a deploy: how many studios one IP may sign up a day	{retire-registry-storefront-session}	{}	{}	2026-12-31 15:12:08.442466+00	root	root@vm	2026-12-05 04:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	47aba18f18c52d2ad673698ed073fc132f3951f0	metering-events	registry	The ledger of metered uses in registry and every tenant schema, and registry's own new studio signup resource, offer and entitlement	{signup-limit-settings}	{}	{}	2026-12-31 15:12:08.487458+00	root	root@vm	2026-12-06 01:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	16a8386bc734b33c1bd052fddfbe34bb30b6d6cd	metering-backfill	registry	Sent emails and workflow runs already on record become backfilled metering events in registry and every tenant schema, never reported to Stripe	{metering-events}	{}	{}	2026-12-31 15:12:08.531807+00	root	root@vm	2026-12-06 02:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	a9168d203cd84803edc1938bbe949cbcd13041cb	offer-version-meters	registry	Offer versions carry meters and holder allowances, resources carry everyone-limits, in registry and every tenant schema	{metering-backfill}	{}	{}	2026-12-31 15:12:08.569797+00	root	root@vm	2026-12-06 03:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	86a289bca6302da73c51535da49c651b44dffbc7	solo-v5-metering	registry	Solo v5 meters email sends and workflow runs at $0 and allows 200 bulk emails until a domain is verified; each v4 holder moves onto it; the daily mail cap setting goes	{offer-version-meters}	{}	{}	2026-12-31 15:12:08.614348+00	root	root@vm	2026-12-06 04:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	9efab4d5030004e4dffa10ef7cd1811c81e37edd	messages-cancelled	registry	Staff can cancel a scheduled message not yet sent: messages.cancelled_at in registry and every tenant schema	{solo-v5-metering}	{}	{}	2026-12-31 15:12:08.645033+00	root	root@vm	2026-12-06 05:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	e9cca098769072ef3e0bc99616a258e52039c5bb	signup-daily-limit	registry	Ten new studio signups a day by the New York date; waitlist entries and notifications can be held by a person with no account, in registry and every tenant schema	{messages-cancelled}	{}	{}	2026-12-31 15:12:08.701121+00	root	root@vm	2026-12-06 06:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	e543339f79ec4ba87def50060e5109e05c7b45a2	signup-waitlist-notification-types	registry	A person waiting for a studio signup place is told they joined, that a place is theirs, and that it lapsed	{signup-daily-limit}	{}	{}	2026-12-31 15:12:08.7283+00	root	root@vm	2026-12-06 07:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	ebd1d867cca0ce35f6d943ddf48b68fdeab47cae	tenant-signup-checks-place	registry	Registry's stored tenant-signup is cleared so import rebuilds it with a first step that checks for a place	{signup-waitlist-notification-types}	{}	{}	2026-12-31 15:12:08.758506+00	root	root@vm	2026-12-06 08:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	2f6bfe5ebd8457fe700e62c9ca531162ac34ef20	metering-stripe-customers	registry	A tenant holder's Stripe Customer and an entitlement's $0 metered subscription are stored once, in registry and every tenant schema	{tenant-signup-checks-place}	{}	{}	2026-12-31 15:12:08.797314+00	root	root@vm	2026-12-06 09:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	929c102816dca299c9b2bd4d2633b29dcb0439fe	metering-subscription-replaceable	registry	An entitlement's Stripe subscription, once recorded as ended, may be replaced by a new one; a live id is still never overwritten	{metering-stripe-customers}	{}	{}	2026-12-31 15:12:08.829091+00	root	root@vm	2026-12-06 10:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	6f5828c7b7a5d2294dfdb53148f20945f66e6581	oauth-connector	registry	OAuth clients, authorization codes and tokens for the Claude connector, in registry and every tenant schema	{metering-subscription-replaceable}	{}	{}	2026-12-31 15:12:08.867754+00	root	root@vm	2026-12-07 00:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	c07973a4348560c47e25db4eb3df62c2043f525c	users-finances	registry	A studio's users carry a finances flag, so an administrator can let a staff member see the money	{oauth-connector}	{}	{}	2026-12-31 15:12:08.898812+00	root	root@vm	2026-12-07 01:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	d5f511f7f2d8213e93f9ffbef42031b072c3e9a9	copy-user-resets-finances	registry	copy_user never carries a finances grant from one studio's users row into another's	{users-finances}	{}	{}	2026-12-31 15:12:08.928587+00	root	root@vm	2026-12-07 02:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	da31dcbedc2f5d924523e6731cf917bda0bb9a72	connector-tool-calls-meter	registry	Every MCP tool call is one use on an unpriced connector_tool_calls meter, in the ledger of registry and every tenant schema	{copy-user-resets-finances}	{}	{}	2026-12-31 15:12:08.967839+00	root	root@vm	2026-12-08 00:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	a9e868047b2715090eff2512e29f3c93552aeb65	tenant-signup-review-label	registry	The stored tenant-signup review step is labelled "Review and create", not "Review and pay"	{connector-tool-calls-meter}	{}	{}	2026-12-31 15:12:08.994402+00	root	root@vm	2026-12-09 00:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	914e4acb54bce95c07c93d4b6ecd0b40d80ab90a	workflow-builder-admin-only	registry	The workflow builder is for admins alone: stored workflow-creation roles narrowed in registry and every tenant schema	{tenant-signup-review-label}	{}	{}	2026-12-31 15:12:09.03182+00	root	root@vm	2026-12-09 01:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	d36e99994ef9be9065e846bb27dcddd874273fa4	payments-pending-refunds-index	registry	A GIN index on payments.metadata pending_refunds backs the held-refund lookup, in registry and every tenant schema	{workflow-builder-admin-only}	{}	{}	2026-12-31 15:12:09.072225+00	root	root@vm	2026-12-09 02:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	a2bad3d506d9955b315a27ff0f3b50335ca2430f	clone-schema-keeps-triggers	registry	clone_schema keeps deferrable, WHEN and UPDATE OF on triggers; registry.sync_tenant_code re-copies functions and triggers into every tenant	{payments-pending-refunds-index}	{}	{}	2026-12-31 15:12:09.108105+00	root	root@vm	2026-12-09 03:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	8094eb31ac6b4bf6c669d1dbcc315dedfabfa6b0	platform-term-trigger-isolation-note	registry	The platform-term overlap trigger's function states in a comment that it is race-safe only under READ COMMITTED	{clone-schema-keeps-triggers}	{}	{}	2026-12-31 15:12:09.141257+00	root	root@vm	2026-12-09 04:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	3bae01efa9f31c21e2d49a97ccb4301eb50e96c8	entitlement-integrity-guards	registry	An entitlement's payer is never its holder and a child's is always named; an active period shortens only by ending or an in-place change	{platform-term-trigger-isolation-note}	{}	{}	2026-12-31 15:12:09.177081+00	root	root@vm	2026-12-09 05:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	9612cc39be8ffda2fdc147f94754cc195e6d5c1c	entitlement-schedule-kinds-listed	registry	The one-phase exclusion names the schedule plan kind instead of denying the discrete ones, and holds are indexed by resource	{entitlement-integrity-guards}	{}	{}	2026-12-31 15:12:09.212137+00	root	root@vm	2026-12-09 06:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	5be0db19c0839011877646053c0c404c5e7d86c8	registry-resource-names-unique	registry	A name identifies one of registry's resources: the platform's rights and allowances are found by it	{entitlement-schedule-kinds-listed}	{}	{}	2026-12-31 15:12:09.243269+00	root	root@vm	2026-12-09 07:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	da2adcd9ce4d7b2b7b79b658a4118eea2b733d46	workflow-provenance	registry	Each workflow records which tenant authored it and whether it is disabled, in registry and every tenant schema	{registry-resource-names-unique}	{}	{}	2026-12-31 15:12:09.283901+00	root	root@vm	2026-12-10 08:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	0b92ea193f3bed6947e3a21d0f62dd493797cd56	own-workflow-run-rights	registry	A tenant holds a $0 run right to each workflow it authors, and its entitlements name their holder in registry.tenants	{workflow-provenance}	{}	{}	2026-12-31 15:12:09.313137+00	root	root@vm	2026-12-11 09:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	2b19925d649fd1fd59eef1c3431145e09dc8c977	metering-events-holder-in-registry	registry	A tenant schema's metering events name their holder in registry.tenants, so a use of an author's workflow is held by the tenant that ran it	{own-workflow-run-rights}	{}	{}	2026-12-31 15:12:09.34598+00	root	root@vm	2026-12-11 10:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	f4e167fb918bfefdcd792b9223bc68a1e0b92cd9	allowance-per-entitlement	registry	An allowance may count per holder (every use) or per entitlement (each pack its own)	{metering-events-holder-in-registry}	{}	{}	2026-12-31 15:12:09.381709+00	root	root@vm	2026-12-12 09:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	f97a488e4ab302f0815719be7a9e438d7d91fc3d	drop-stale-admin-task-selection	registry	Remove the admin dashboard's leftover step naming the deleted AdminTaskSelection class	{allowance-per-entitlement}	{}	{}	2026-12-31 15:12:09.420508+00	root	root@vm	2026-12-14 09:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	1573e23b9566590610e5fe7d88c91e86715f6976	rebuild-stale-location-management	registry	Remove the location-management stored before its YAML grew to four steps, so import rebuilds it	{drop-stale-admin-task-selection}	{}	{}	2026-12-31 15:12:09.457929+00	root	root@vm	2026-12-14 09:30:00+00	Chris Prather	chris.prather@tamarou.com
deploy	693d4318d40047a749eadd420e5b1c1efe492c6b	retire-stale-workflows	registry	Seven dead or superseded workflows are deleted; Solo v6 lists no run right for them	{drop-stale-admin-task-selection}	{}	{}	2026-12-31 15:12:09.523298+00	root	root@vm	2026-12-14 10:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	77a31ef8fd0a0b87ddbeb57c0885772f412d8614	tenant-brands	registry	registry.tenant_brands: one brand row per tenant (display name, accent, logo), seeded with the platform's	{retire-stale-workflows}	{}	{}	2026-12-31 15:12:09.563499+00	root	root@vm	2026-12-15 09:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	10b1015b10bbed3aa18f0794f8ba1b70eb219ca2	tenant-not-studio-labels	registry	Stored step labels and workflow descriptions that called the customer organisation a studio say tenant, in registry and every tenant schema; tenant edits are kept	{tenant-brands}	{}	{}	2026-12-31 15:12:09.602231+00	root	root@vm	2026-12-15 10:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	2b86ec657987335d5051f78f8b4496af4b2141c5	workflow-requires-holding	registry	A workflow may require that the tenant hold a named resource; platform-fee-refund-exception requires operator, in registry and every tenant schema	{tenant-not-studio-labels}	{}	{}	2026-12-31 15:12:09.634902+00	root	root@vm	2026-12-16 09:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	5e6edc78ed324be89f0c9131616c79120a973027	user-creation-people-landing	registry	user-creation's first step names PeopleLanding, the people page's class, in registry and every tenant schema; edited copies are kept	{workflow-requires-holding}	{}	{}	2026-12-31 15:12:09.664986+00	root	root@vm	2026-12-16 10:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	1d99a2f94dc663898153f7ac2b54a919bb443ff3	homes-precheck	registry	Before the default homes: stop on edited tenant copies of the home templates, and name each schema whose home metadata the defaults will skip	{user-creation-people-landing}	{}	{}	2026-12-31 15:12:09.690521+00	root	root@vm	2026-12-16 11:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	7bd083af2806121598f6df5a5d76845eaecdb797	admin-dashboard-home	registry	admin-dashboard is the admin and staff home: its first step gets home_for, home_rank and the menu, in registry and every tenant schema; edited copies are kept	{homes-precheck}	{}	{}	2026-12-31 15:12:09.724781+00	root	root@vm	2026-12-16 12:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	4ee4d59f4df63051b84ecd7887a5060b3c62d958	storefront-family-home	registry	tenant-storefront is the parent and student home: its first step gets home_for, home_rank and the family menu, in registry and every tenant schema whose storefront it is; edited copies are kept	{admin-dashboard-home}	{}	{}	2026-12-31 15:12:09.763937+00	root	root@vm	2026-12-16 13:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	5c351955006fbc2a3b298056dc6b8a31af932a8f	homes-precheck-remedy	registry	Name each unedited, unstamped home template copy again, with a remedy that stamps that copy alone	{storefront-family-home}	{}	{}	2026-12-31 15:12:09.793744+00	root	root@vm	2026-12-16 14:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	9ffcbf32f474d732bd85afa59ec5b0310d9ec350	shell-precheck	registry	Before the shell: stop on edited template copies that name a removed layout or use an app.css section 13 class, and stamp each unedited, unstamped copy that does, so registry's import refreshes it	{homes-precheck-remedy}	{}	{}	2026-12-31 15:12:09.855995+00	root	root@vm	2026-12-16 15:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	45cf97a60bb1287516fdfcbbda3cfa64fa179fff	background-workflows	registry	attendance-check and entitlement-stripe-move are background: background: true merges into their first step's metadata in registry and every tenant schema	{shell-precheck}	{}	{}	2026-12-31 15:12:09.891056+00	root	root@vm	2026-12-17 10:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	e1aa327d7ebf2ee0ec3623b67b2a3268e1abb02b	remove-old-layout-rows	registry	Delete registry's rows for layouts/dashboard, default and teacher, which the shell replaced; a release still serving reads them from its own files	{background-workflows}	{}	{}	2026-12-31 15:12:09.921325+00	root	root@vm	2026-12-17 12:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	eea8d6b14504e61161d4118abb9248c95dec9eb3	program-creation-admin-only	registry	program-creation is admin only: its roles narrow from [admin, staff] to [admin] in registry and every tenant schema; edited copies are kept	{remove-old-layout-rows}	{}	{}	2026-12-31 15:12:09.958665+00	root	root@vm	2026-12-17 14:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	069ff918ced172a901319532ea30ae69920cb75f	tenant-message-reach	registry	registry.tenants.message_reach: whom program and session messages reach (payers, attendees or both); NULL is the default, payers and attendees	{program-creation-admin-only}	{}	{}	2026-12-31 15:12:09.996467+00	root	root@vm	2026-12-17 16:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	85e8cccabda474dc1a87298a3a2bd7633f2c59ff	self-offers-never-expire	registry	Every published offer a schema makes to itself says its rights never expire, in registry and every tenant schema, and so does the run right registry is given at import	{tenant-message-reach}	{}	{}	2026-12-31 15:12:10.041504+00	root	root@vm	2026-12-23 01:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	56c5ed3244577542b4365c03fda2830305240d05	remove-leftover-template-rows	registry	Delete registry's 31 template rows whose pages were deleted or renamed; a row a registry workflow still uses is kept and named	{self-offers-never-expire}	{}	{}	2026-12-31 15:12:10.080043+00	root	root@vm	2026-12-23 17:25:00+00	Chris Prather	chris.prather@tamarou.com
deploy	e6e1aa89c4493a975c64210c50483c537508641d	remove-landing-page-row	registry	Delete registry's template row for the old landing page, index; a row a registry workflow step points to is kept and named	{remove-leftover-template-rows}	{}	{}	2026-12-31 15:12:10.111546+00	root	root@vm	2026-12-23 20:26:00+00	Chris Prather	chris.prather@tamarou.com
deploy	4e151067d882d8b9d474781dff139b123bdf6a84	retire-template-editor	registry	Delete registry's template-editor workflow with its steps and runs, and its entry in each home menu, in registry and every tenant schema; a tenant's own workflow of that slug, and every template row, stay	{remove-landing-page-row}	{}	{}	2026-12-31 15:12:10.143584+00	root	root@vm	2026-12-26 03:10:00+00	Chris Prather	chris.prather@tamarou.com
deploy	fae683060671ec26c18e02f906eed84c5eb2ce9f	copy-workflow-without-templates	registry	copy_workflow copies no stored template and links no step to one, in registry and every tenant schema; it drops nothing and changes no row	{retire-template-editor}	{}	{}	2026-12-31 15:12:10.175054+00	root	root@vm	2026-12-26 05:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	793f1144c9b6254ede2d56ea6266759a4b34984e	theme-pages	registry	theme_pages and theme_settings in registry and every tenant schema: each revision of a tenant's own pages, which version of the theme it is on, and whether its theme is its own	{copy-workflow-without-templates}	{}	{}	2026-12-31 15:12:10.214745+00	root	root@vm	2026-12-26 17:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	97adff987b717047ea2bcfa03e721433d06f7d79	platform-pages-menu	registry	The menu of the platform's home gets an entry for the page editor, in registry alone; a menu that was changed is kept and named	{theme-pages}	{}	{}	2026-12-31 15:12:10.245404+00	root	root@vm	2026-12-27 06:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	304ca99bd95d2ae894d55a10709212e2eafb1695	magic-link-code-tries	registry	magic_link_tokens.code_tries in registry and every tenant schema: how often the code of a sign-in mail was tried	{platform-pages-menu}	{}	{}	2026-12-31 15:12:10.279134+00	root	root@vm	2026-12-27 14:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	7cf02bb307120c684526aab40dc1982cd571d1c0	solo-grants-page-editor	registry	Solo v7: v6's terms and set with run:page-editor and without run:template-editor; each active v6 holder moves onto it, and each default admin-dashboard menu, in registry and every tenant schema, gets the page editor's entry	{magic-link-code-tries}	{}	{}	2026-12-31 15:12:10.336699+00	root	root@vm	2026-12-27 23:30:00+00	Chris Prather	chris.prather@tamarou.com
deploy	81085d9bd5e67920435a4075d612d7e9f787eaaf	workflow-run-steps	registry	workflow_run_steps in registry and every tenant schema: one row each time a step of a run is processed, with who did it and how it ended	{solo-grants-page-editor}	{}	{}	2026-12-31 15:12:10.372553+00	root	root@vm	2026-12-28 06:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	cfbadd1814b924aa3d49b8fa4d872eee45c375e9	workflow-plain-words	registry	The names and descriptions of the shipped workflows in plain words, in registry and every tenant schema; words that Registry did not write are kept	{workflow-run-steps}	{}	{}	2026-12-31 15:12:10.411889+00	root	root@vm	2026-12-29 01:30:00+00	Chris Prather	chris.prather@tamarou.com
deploy	ec4bca6af18cac831359139ca1202cac970ccec3	offers-removed-at	registry	offers.removed_at in registry and every tenant schema: when an offer was removed, empty for one that was not	{workflow-plain-words}	{}	{}	2026-12-31 15:12:10.440385+00	root	root@vm	2026-12-29 22:30:00+00	Chris Prather	chris.prather@tamarou.com
deploy	73e663d7dc4356b5e65fea2fb092a64e80baa531	solo-grants-offer-withdrawal	registry	Solo v8: v7's terms and set with run:offer-withdrawal; each active v7 holder moves onto it, on the same plan and terms	{offers-removed-at}	{}	{}	2026-12-31 15:12:10.495936+00	root	root@vm	2026-12-29 22:40:00+00	Chris Prather	chris.prather@tamarou.com
deploy	dc2bbb4b1f6d07a09a370fe712f28d542bf0de70	workflow-step-labels	registry	copy_workflow copies a step's label, and the shipped steps that had none get one, in registry and every tenant schema; steps that a tenant changed are kept	{solo-grants-offer-withdrawal}	{}	{}	2026-12-31 15:12:10.536752+00	root	root@vm	2026-12-30 09:00:00+00	Chris Prather	chris.prather@tamarou.com
deploy	b78dcce1fdc886820fb0d9e823632a3adf7d02e7	workflow-runs-starter-index	registry	An index on workflow_runs in registry and every tenant schema, by the person that the data of a run names and when it began	{workflow-step-labels}	{}	{}	2026-12-31 15:12:10.570029+00	root	root@vm	2026-12-30 09:30:00+00	Chris Prather	chris.prather@tamarou.com
deploy	d38ab8f20314cb1fc5021aa3f31b42453b4f6d17	usernames-need-not-be-unique	registry	Two accounts may have the same username: users.username has no UNIQUE constraint in registry and every tenant schema	{workflow-runs-starter-index}	{}	{}	2026-12-31 15:12:10.608899+00	root	root@vm	2026-12-31 09:00:00+00	Chris Prather	chris.prather@tamarou.com
\.


--
-- Data for Name: projects; Type: TABLE DATA; Schema: sqitch; Owner: postgres
--

COPY sqitch.projects (project, uri, created_at, creator_name, creator_email) FROM stdin;
registry	\N	2026-12-31 15:12:02.703988+00	root	root@vm
\.


--
-- Data for Name: releases; Type: TABLE DATA; Schema: sqitch; Owner: postgres
--

COPY sqitch.releases (version, installed_at, installer_name, installer_email) FROM stdin;
1.1	2026-12-31 15:12:02.702571+00	root	root@vm
\.


--
-- Data for Name: tags; Type: TABLE DATA; Schema: sqitch; Owner: postgres
--

COPY sqitch.tags (tag_id, tag, project, change_id, note, committed_at, committer_name, committer_email, planned_at, planner_name, planner_email) FROM stdin;
\.


--
-- Name: old_after_school_shapes old_after_school_shapes_pkey; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.old_after_school_shapes
    ADD CONSTRAINT old_after_school_shapes_pkey PRIMARY KEY (schema_name, seq);


--
-- Name: api_keys api_keys_key_hash_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.api_keys
    ADD CONSTRAINT api_keys_key_hash_key UNIQUE (key_hash);


--
-- Name: api_keys api_keys_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.api_keys
    ADD CONSTRAINT api_keys_pkey PRIMARY KEY (id);


--
-- Name: entitlement_past_due_invoices entitlement_past_due_invoices_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlement_past_due_invoices
    ADD CONSTRAINT entitlement_past_due_invoices_pkey PRIMARY KEY (entitlement_id, invoice_id);


--
-- Name: entitlement_refunds entitlement_refunds_entitlement_id_stripe_refund_id_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlement_refunds
    ADD CONSTRAINT entitlement_refunds_entitlement_id_stripe_refund_id_key UNIQUE (entitlement_id, stripe_refund_id);


--
-- Name: entitlement_refunds entitlement_refunds_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlement_refunds
    ADD CONSTRAINT entitlement_refunds_pkey PRIMARY KEY (id);


--
-- Name: entitlement_requests entitlement_requests_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlement_requests
    ADD CONSTRAINT entitlement_requests_pkey PRIMARY KEY (id);


--
-- Name: entitlement_requests entitlement_requests_workflow_run_id_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlement_requests
    ADD CONSTRAINT entitlement_requests_workflow_run_id_key UNIQUE (workflow_run_id);


--
-- Name: entitlement_units entitlement_units_entitlement_id_resource_id_excl; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlement_units
    ADD CONSTRAINT entitlement_units_entitlement_id_resource_id_excl EXCLUDE USING gist (entitlement_id WITH =, resource_id WITH <>);


--
-- Name: entitlement_units entitlement_units_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlement_units
    ADD CONSTRAINT entitlement_units_pkey PRIMARY KEY (resource_id, unit, entitlement_id);


--
-- Name: entitlement_uses entitlement_uses_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlement_uses
    ADD CONSTRAINT entitlement_uses_pkey PRIMARY KEY (entitlement_id, event_id);


--
-- Name: entitlements entitlements_coalesce_offer_id_in_effect_excl; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlements
    ADD CONSTRAINT entitlements_coalesce_offer_id_in_effect_excl EXCLUDE USING gist (COALESCE(holder_user_id, holder_family_member_id, holder_tenant_id) WITH =, offer_id WITH =, in_effect WITH &&) WHERE ((plan_kind = 'percentage_of_sales'::text));


--
-- Name: entitlements entitlements_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlements
    ADD CONSTRAINT entitlements_pkey PRIMARY KEY (id);


--
-- Name: entitlements entitlements_stripe_subscription_id_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlements
    ADD CONSTRAINT entitlements_stripe_subscription_id_key UNIQUE (stripe_subscription_id);


--
-- Name: entitlements entitlements_transferred_from_entitlement_id_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlements
    ADD CONSTRAINT entitlements_transferred_from_entitlement_id_key UNIQUE (transferred_from_entitlement_id);


--
-- Name: events events_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.events
    ADD CONSTRAINT events_pkey PRIMARY KEY (id);


--
-- Name: events events_session_resource_id_time_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.events
    ADD CONSTRAINT events_session_resource_id_time_key UNIQUE (session_resource_id, "time");


--
-- Name: family_members family_members_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.family_members
    ADD CONSTRAINT family_members_pkey PRIMARY KEY (id);


--
-- Name: holds holds_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.holds
    ADD CONSTRAINT holds_pkey PRIMARY KEY (id);


--
-- Name: locations locations_name_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.locations
    ADD CONSTRAINT locations_name_key UNIQUE (name);


--
-- Name: locations locations_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.locations
    ADD CONSTRAINT locations_pkey PRIMARY KEY (id);


--
-- Name: locations locations_slug_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.locations
    ADD CONSTRAINT locations_slug_key UNIQUE (slug);


--
-- Name: magic_link_tokens magic_link_tokens_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.magic_link_tokens
    ADD CONSTRAINT magic_link_tokens_pkey PRIMARY KEY (id);


--
-- Name: magic_link_tokens magic_link_tokens_token_hash_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.magic_link_tokens
    ADD CONSTRAINT magic_link_tokens_token_hash_key UNIQUE (token_hash);


--
-- Name: message_recipients message_recipients_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.message_recipients
    ADD CONSTRAINT message_recipients_pkey PRIMARY KEY (id);


--
-- Name: message_templates message_templates_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.message_templates
    ADD CONSTRAINT message_templates_pkey PRIMARY KEY (id);


--
-- Name: messages messages_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.messages
    ADD CONSTRAINT messages_pkey PRIMARY KEY (id);


--
-- Name: metering_events metering_events_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.metering_events
    ADD CONSTRAINT metering_events_pkey PRIMARY KEY (id);


--
-- Name: metering_events metering_events_source_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.metering_events
    ADD CONSTRAINT metering_events_source_key UNIQUE (source_kind, source_id);


--
-- Name: notifications notifications_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.notifications
    ADD CONSTRAINT notifications_pkey PRIMARY KEY (id);


--
-- Name: oauth_authorization_codes oauth_authorization_codes_code_hash_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.oauth_authorization_codes
    ADD CONSTRAINT oauth_authorization_codes_code_hash_key UNIQUE (code_hash);


--
-- Name: oauth_authorization_codes oauth_authorization_codes_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.oauth_authorization_codes
    ADD CONSTRAINT oauth_authorization_codes_pkey PRIMARY KEY (id);


--
-- Name: oauth_clients oauth_clients_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.oauth_clients
    ADD CONSTRAINT oauth_clients_pkey PRIMARY KEY (id);


--
-- Name: oauth_tokens oauth_tokens_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.oauth_tokens
    ADD CONSTRAINT oauth_tokens_pkey PRIMARY KEY (id);


--
-- Name: oauth_tokens oauth_tokens_token_hash_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.oauth_tokens
    ADD CONSTRAINT oauth_tokens_token_hash_key UNIQUE (token_hash);


--
-- Name: offer_version_meters offer_version_meters_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.offer_version_meters
    ADD CONSTRAINT offer_version_meters_pkey PRIMARY KEY (offer_version_id, meter_key);


--
-- Name: offer_version_payment_plans offer_version_payment_plans_offer_version_id_id_kind_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.offer_version_payment_plans
    ADD CONSTRAINT offer_version_payment_plans_offer_version_id_id_kind_key UNIQUE (offer_version_id, id, kind);


--
-- Name: offer_version_payment_plans offer_version_payment_plans_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.offer_version_payment_plans
    ADD CONSTRAINT offer_version_payment_plans_pkey PRIMARY KEY (offer_version_id, id);


--
-- Name: offer_version_resources offer_version_resources_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.offer_version_resources
    ADD CONSTRAINT offer_version_resources_pkey PRIMARY KEY (offer_version_id, resource_id);


--
-- Name: offer_versions offer_versions_id_offer_id_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.offer_versions
    ADD CONSTRAINT offer_versions_id_offer_id_key UNIQUE (id, offer_id);


--
-- Name: offer_versions offer_versions_offer_version_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.offer_versions
    ADD CONSTRAINT offer_versions_offer_version_key UNIQUE (offer_id, version);


--
-- Name: offer_versions offer_versions_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.offer_versions
    ADD CONSTRAINT offer_versions_pkey PRIMARY KEY (id);


--
-- Name: offers offers_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.offers
    ADD CONSTRAINT offers_pkey PRIMARY KEY (id);


--
-- Name: outcome_definitions outcome_definitions_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.outcome_definitions
    ADD CONSTRAINT outcome_definitions_pkey PRIMARY KEY (id);


--
-- Name: passkeys passkeys_credential_id_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.passkeys
    ADD CONSTRAINT passkeys_credential_id_key UNIQUE (credential_id);


--
-- Name: passkeys passkeys_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.passkeys
    ADD CONSTRAINT passkeys_pkey PRIMARY KEY (id);


--
-- Name: payments payments_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.payments
    ADD CONSTRAINT payments_pkey PRIMARY KEY (id);


--
-- Name: platform_settings platform_settings_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.platform_settings
    ADD CONSTRAINT platform_settings_pkey PRIMARY KEY (key);


--
-- Name: program_types program_types_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.program_types
    ADD CONSTRAINT program_types_pkey PRIMARY KEY (id);


--
-- Name: program_types program_types_slug_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.program_types
    ADD CONSTRAINT program_types_slug_key UNIQUE (slug);


--
-- Name: projects projects_name_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.projects
    ADD CONSTRAINT projects_name_key UNIQUE (name);


--
-- Name: projects projects_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.projects
    ADD CONSTRAINT projects_pkey PRIMARY KEY (id);


--
-- Name: projects projects_slug_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.projects
    ADD CONSTRAINT projects_slug_key UNIQUE (slug);


--
-- Name: resources resources_event_id_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.resources
    ADD CONSTRAINT resources_event_id_key UNIQUE (event_id);


--
-- Name: resources resources_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.resources
    ADD CONSTRAINT resources_pkey PRIMARY KEY (id);


--
-- Name: subscription_events subscription_events_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.subscription_events
    ADD CONSTRAINT subscription_events_pkey PRIMARY KEY (id);


--
-- Name: subscription_events subscription_events_stripe_event_id_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.subscription_events
    ADD CONSTRAINT subscription_events_stripe_event_id_key UNIQUE (stripe_event_id);


--
-- Name: templates templates_name_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.templates
    ADD CONSTRAINT templates_name_key UNIQUE (name);


--
-- Name: templates templates_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.templates
    ADD CONSTRAINT templates_pkey PRIMARY KEY (id);


--
-- Name: templates templates_slug_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.templates
    ADD CONSTRAINT templates_slug_key UNIQUE (slug);


--
-- Name: tenant_brands tenant_brands_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.tenant_brands
    ADD CONSTRAINT tenant_brands_pkey PRIMARY KEY (tenant_id);


--
-- Name: tenant_domains tenant_domains_domain_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.tenant_domains
    ADD CONSTRAINT tenant_domains_domain_key UNIQUE (domain);


--
-- Name: tenant_domains tenant_domains_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.tenant_domains
    ADD CONSTRAINT tenant_domains_pkey PRIMARY KEY (id);


--
-- Name: tenant_profiles tenant_profiles_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.tenant_profiles
    ADD CONSTRAINT tenant_profiles_pkey PRIMARY KEY (tenant_id);


--
-- Name: tenant_users tenant_users_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.tenant_users
    ADD CONSTRAINT tenant_users_pkey PRIMARY KEY (tenant_id, user_id);


--
-- Name: tenants tenants_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.tenants
    ADD CONSTRAINT tenants_pkey PRIMARY KEY (id);


--
-- Name: tenants tenants_slug_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.tenants
    ADD CONSTRAINT tenants_slug_key UNIQUE (slug);


--
-- Name: tenants tenants_stripe_customer_id_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.tenants
    ADD CONSTRAINT tenants_stripe_customer_id_key UNIQUE (stripe_customer_id);


--
-- Name: theme_pages theme_pages_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.theme_pages
    ADD CONSTRAINT theme_pages_pkey PRIMARY KEY (id);


--
-- Name: theme_settings theme_settings_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.theme_settings
    ADD CONSTRAINT theme_settings_pkey PRIMARY KEY (only_row);


--
-- Name: user_preferences user_preferences_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.user_preferences
    ADD CONSTRAINT user_preferences_pkey PRIMARY KEY (id);


--
-- Name: user_preferences user_preferences_user_id_preference_key_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.user_preferences
    ADD CONSTRAINT user_preferences_user_id_preference_key_key UNIQUE (user_id, preference_key);


--
-- Name: user_profiles user_profiles_email_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.user_profiles
    ADD CONSTRAINT user_profiles_email_key UNIQUE (email);


--
-- Name: user_profiles user_profiles_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.user_profiles
    ADD CONSTRAINT user_profiles_pkey PRIMARY KEY (user_id);


--
-- Name: users users_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.users
    ADD CONSTRAINT users_pkey PRIMARY KEY (id);


--
-- Name: waitlist_entries waitlist_entries_offer_token_hash_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.waitlist_entries
    ADD CONSTRAINT waitlist_entries_offer_token_hash_key UNIQUE (offer_token_hash);


--
-- Name: waitlist_entries waitlist_entries_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.waitlist_entries
    ADD CONSTRAINT waitlist_entries_pkey PRIMARY KEY (id);


--
-- Name: webhook_events webhook_events_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.webhook_events
    ADD CONSTRAINT webhook_events_pkey PRIMARY KEY (id);


--
-- Name: webhook_events webhook_events_stripe_event_id_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.webhook_events
    ADD CONSTRAINT webhook_events_stripe_event_id_key UNIQUE (stripe_event_id);


--
-- Name: workflow_run_steps workflow_run_steps_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.workflow_run_steps
    ADD CONSTRAINT workflow_run_steps_pkey PRIMARY KEY (id);


--
-- Name: workflow_runs workflow_runs_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.workflow_runs
    ADD CONSTRAINT workflow_runs_pkey PRIMARY KEY (id);


--
-- Name: workflow_steps workflow_steps_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.workflow_steps
    ADD CONSTRAINT workflow_steps_pkey PRIMARY KEY (id);


--
-- Name: workflow_steps workflow_steps_workflow_id_slug_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.workflow_steps
    ADD CONSTRAINT workflow_steps_workflow_id_slug_key UNIQUE (workflow_id, slug);


--
-- Name: workflows workflows_name_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.workflows
    ADD CONSTRAINT workflows_name_key UNIQUE (name);


--
-- Name: workflows workflows_pkey; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.workflows
    ADD CONSTRAINT workflows_pkey PRIMARY KEY (id);


--
-- Name: workflows workflows_slug_key; Type: CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.workflows
    ADD CONSTRAINT workflows_slug_key UNIQUE (slug);


--
-- Name: changes changes_pkey; Type: CONSTRAINT; Schema: sqitch; Owner: postgres
--

ALTER TABLE ONLY sqitch.changes
    ADD CONSTRAINT changes_pkey PRIMARY KEY (change_id);


--
-- Name: changes changes_project_script_hash_key; Type: CONSTRAINT; Schema: sqitch; Owner: postgres
--

ALTER TABLE ONLY sqitch.changes
    ADD CONSTRAINT changes_project_script_hash_key UNIQUE (project, script_hash);


--
-- Name: dependencies dependencies_pkey; Type: CONSTRAINT; Schema: sqitch; Owner: postgres
--

ALTER TABLE ONLY sqitch.dependencies
    ADD CONSTRAINT dependencies_pkey PRIMARY KEY (change_id, dependency);


--
-- Name: events events_pkey; Type: CONSTRAINT; Schema: sqitch; Owner: postgres
--

ALTER TABLE ONLY sqitch.events
    ADD CONSTRAINT events_pkey PRIMARY KEY (change_id, committed_at);


--
-- Name: projects projects_pkey; Type: CONSTRAINT; Schema: sqitch; Owner: postgres
--

ALTER TABLE ONLY sqitch.projects
    ADD CONSTRAINT projects_pkey PRIMARY KEY (project);


--
-- Name: projects projects_uri_key; Type: CONSTRAINT; Schema: sqitch; Owner: postgres
--

ALTER TABLE ONLY sqitch.projects
    ADD CONSTRAINT projects_uri_key UNIQUE (uri);


--
-- Name: releases releases_pkey; Type: CONSTRAINT; Schema: sqitch; Owner: postgres
--

ALTER TABLE ONLY sqitch.releases
    ADD CONSTRAINT releases_pkey PRIMARY KEY (version);


--
-- Name: tags tags_pkey; Type: CONSTRAINT; Schema: sqitch; Owner: postgres
--

ALTER TABLE ONLY sqitch.tags
    ADD CONSTRAINT tags_pkey PRIMARY KEY (tag_id);


--
-- Name: tags tags_project_tag_key; Type: CONSTRAINT; Schema: sqitch; Owner: postgres
--

ALTER TABLE ONLY sqitch.tags
    ADD CONSTRAINT tags_project_tag_key UNIQUE (project, tag);


--
-- Name: entitlement_requests_created_at_id_idx; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX entitlement_requests_created_at_id_idx ON registry.entitlement_requests USING btree (created_at, id) WHERE (state = 'pending'::text);


--
-- Name: entitlement_requests_entitlement_id_created_at_idx; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX entitlement_requests_entitlement_id_created_at_idx ON registry.entitlement_requests USING btree (entitlement_id, created_at);


--
-- Name: entitlement_requests_entitlement_id_idx; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE UNIQUE INDEX entitlement_requests_entitlement_id_idx ON registry.entitlement_requests USING btree (entitlement_id) WHERE (state = 'pending'::text);


--
-- Name: events_project_id_location_id_time_idx; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE UNIQUE INDEX events_project_id_location_id_time_idx ON registry.events USING btree (project_id, location_id, "time") WHERE (session_resource_id IS NULL);


--
-- Name: events_session_resource_id_idx; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX events_session_resource_id_idx ON registry.events USING btree (session_resource_id);


--
-- Name: holds_resource_id_idx; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX holds_resource_id_idx ON registry.holds USING btree (resource_id);


--
-- Name: idx_api_keys_key_hash; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_api_keys_key_hash ON registry.api_keys USING btree (key_hash);


--
-- Name: idx_api_keys_user_id; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_api_keys_user_id ON registry.api_keys USING btree (user_id);


--
-- Name: idx_events_location_id; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_events_location_id ON registry.events USING btree (location_id);


--
-- Name: idx_events_project_id; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_events_project_id ON registry.events USING btree (project_id);


--
-- Name: idx_events_teacher_id; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_events_teacher_id ON registry.events USING btree (teacher_id);


--
-- Name: idx_events_time; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_events_time ON registry.events USING btree ("time");


--
-- Name: idx_family_members_birth_date; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_family_members_birth_date ON registry.family_members USING btree (birth_date);


--
-- Name: idx_family_members_family_id; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_family_members_family_id ON registry.family_members USING btree (family_id);


--
-- Name: idx_family_members_name; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_family_members_name ON registry.family_members USING btree (child_name);


--
-- Name: idx_locations_contact_person; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_locations_contact_person ON registry.locations USING btree (contact_person_id);


--
-- Name: idx_magic_link_tokens_token_hash; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_magic_link_tokens_token_hash ON registry.magic_link_tokens USING btree (token_hash);


--
-- Name: idx_magic_link_tokens_user_id; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_magic_link_tokens_user_id ON registry.magic_link_tokens USING btree (user_id);


--
-- Name: idx_message_recipients_message_id; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_message_recipients_message_id ON registry.message_recipients USING btree (message_id);


--
-- Name: idx_message_recipients_read_at; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_message_recipients_read_at ON registry.message_recipients USING btree (read_at) WHERE (read_at IS NULL);


--
-- Name: idx_message_recipients_recipient_id; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_message_recipients_recipient_id ON registry.message_recipients USING btree (recipient_id);


--
-- Name: idx_message_recipients_unread; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_message_recipients_unread ON registry.message_recipients USING btree (recipient_id, read_at) WHERE (read_at IS NULL);


--
-- Name: idx_message_templates_active; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_message_templates_active ON registry.message_templates USING btree (is_active) WHERE (is_active = true);


--
-- Name: idx_message_templates_scope; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_message_templates_scope ON registry.message_templates USING btree (scope);


--
-- Name: idx_message_templates_type; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_message_templates_type ON registry.message_templates USING btree (message_type);


--
-- Name: idx_messages_created_at; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_messages_created_at ON registry.messages USING btree (created_at);


--
-- Name: idx_messages_scheduled; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_messages_scheduled ON registry.messages USING btree (scheduled_for) WHERE (scheduled_for IS NOT NULL);


--
-- Name: idx_messages_scheduled_for; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_messages_scheduled_for ON registry.messages USING btree (scheduled_for) WHERE (scheduled_for IS NOT NULL);


--
-- Name: idx_messages_scope; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_messages_scope ON registry.messages USING btree (scope, scope_id);


--
-- Name: idx_messages_sender_id; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_messages_sender_id ON registry.messages USING btree (sender_id);


--
-- Name: idx_messages_sent; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_messages_sent ON registry.messages USING btree (sent_at) WHERE (sent_at IS NOT NULL);


--
-- Name: idx_messages_sent_at; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_messages_sent_at ON registry.messages USING btree (sent_at);


--
-- Name: idx_messages_type; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_messages_type ON registry.messages USING btree (message_type);


--
-- Name: idx_messages_unread; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_messages_unread ON registry.message_recipients USING btree (recipient_id, message_id) WHERE (read_at IS NULL);


--
-- Name: idx_notifications_channel; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_notifications_channel ON registry.notifications USING btree (channel);


--
-- Name: idx_notifications_created_at; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_notifications_created_at ON registry.notifications USING btree (created_at);


--
-- Name: idx_notifications_failed_at; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_notifications_failed_at ON registry.notifications USING btree (failed_at);


--
-- Name: idx_notifications_pending; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_notifications_pending ON registry.notifications USING btree (created_at, user_id) WHERE (sent_at IS NULL);


--
-- Name: idx_notifications_read_at; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_notifications_read_at ON registry.notifications USING btree (read_at);


--
-- Name: idx_notifications_sent_at; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_notifications_sent_at ON registry.notifications USING btree (sent_at);


--
-- Name: idx_notifications_type; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_notifications_type ON registry.notifications USING btree (type);


--
-- Name: idx_notifications_user_id; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_notifications_user_id ON registry.notifications USING btree (user_id);


--
-- Name: idx_passkeys_credential_id; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_passkeys_credential_id ON registry.passkeys USING btree (credential_id);


--
-- Name: idx_passkeys_user_id; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_passkeys_user_id ON registry.passkeys USING btree (user_id);


--
-- Name: idx_payments_created_at; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_payments_created_at ON registry.payments USING btree (created_at);


--
-- Name: idx_payments_instalment_set; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_payments_instalment_set ON registry.payments USING btree (stripe_schedule_id, instalment_seq) WHERE (stripe_schedule_id IS NOT NULL);


--
-- Name: idx_payments_instalments_due; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_payments_instalments_due ON registry.payments USING btree (due_date) WHERE ((instalment_seq IS NOT NULL) AND ((status)::text = ANY ((ARRAY['pending'::character varying, 'failed'::character varying])::text[])));


--
-- Name: idx_payments_pending_refunds; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_payments_pending_refunds ON registry.payments USING gin (((metadata -> 'pending_refunds'::text)));


--
-- Name: idx_payments_platform_fee; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_payments_platform_fee ON registry.payments USING btree (platform_offer_version_id) WHERE (platform_fee_cents IS NOT NULL);


--
-- Name: idx_payments_refund_owed; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_payments_refund_owed ON registry.payments USING btree (refund_owed_cents) WHERE (refund_owed_cents > 0);


--
-- Name: idx_payments_status; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_payments_status ON registry.payments USING btree (status);


--
-- Name: idx_payments_stripe_intent; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_payments_stripe_intent ON registry.payments USING btree (stripe_payment_intent_id);


--
-- Name: idx_payments_user_id; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_payments_user_id ON registry.payments USING btree (user_id);


--
-- Name: idx_projects_name; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_projects_name ON registry.projects USING btree (name);


--
-- Name: idx_projects_program_type; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_projects_program_type ON registry.projects USING btree (program_type_slug);


--
-- Name: idx_projects_slug; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_projects_slug ON registry.projects USING btree (slug);


--
-- Name: idx_subscription_events_status; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_subscription_events_status ON registry.subscription_events USING btree (processing_status);


--
-- Name: idx_subscription_events_tenant; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_subscription_events_tenant ON registry.subscription_events USING btree (tenant_id);


--
-- Name: idx_tenant_domains_domain; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_tenant_domains_domain ON registry.tenant_domains USING btree (domain);


--
-- Name: idx_tenant_domains_primary; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE UNIQUE INDEX idx_tenant_domains_primary ON registry.tenant_domains USING btree (tenant_id) WHERE (is_primary = true);


--
-- Name: idx_tenant_domains_tenant_id; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_tenant_domains_tenant_id ON registry.tenant_domains USING btree (tenant_id);


--
-- Name: idx_tenants_created_from_ip_created_at; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_tenants_created_from_ip_created_at ON registry.tenants USING btree (created_from_ip, created_at);


--
-- Name: idx_user_preferences_key; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_user_preferences_key ON registry.user_preferences USING btree (preference_key);


--
-- Name: idx_user_preferences_preference_key; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_user_preferences_preference_key ON registry.user_preferences USING btree (preference_key);


--
-- Name: idx_user_preferences_user_id; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_user_preferences_user_id ON registry.user_preferences USING btree (user_id);


--
-- Name: idx_user_preferences_user_key; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_user_preferences_user_key ON registry.user_preferences USING btree (user_id, preference_key);


--
-- Name: idx_user_profiles_email; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_user_profiles_email ON registry.user_profiles USING btree (email);


--
-- Name: idx_user_profiles_user_id; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_user_profiles_user_id ON registry.user_profiles USING btree (user_id);


--
-- Name: idx_users_deactivated_at; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX idx_users_deactivated_at ON registry.users USING btree (deactivated_at) WHERE (deactivated_at IS NOT NULL);


--
-- Name: location_address_gin; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX location_address_gin ON registry.locations USING gin (address_info);


--
-- Name: metering_events_holder_resource; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX metering_events_holder_resource ON registry.metering_events USING btree (holder_tenant_id, resource_id);


--
-- Name: metering_events_unreported; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX metering_events_unreported ON registry.metering_events USING btree (occurred_at) WHERE ((stripe_reported_at IS NULL) AND (NOT backfilled));


--
-- Name: oauth_tokens_grant_id_idx; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX oauth_tokens_grant_id_idx ON registry.oauth_tokens USING btree (grant_id);


--
-- Name: oauth_tokens_user_id_idx; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX oauth_tokens_user_id_idx ON registry.oauth_tokens USING btree (user_id);


--
-- Name: offer_versions_one_current_per_offer; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE UNIQUE INDEX offer_versions_one_current_per_offer ON registry.offer_versions USING btree (offer_id) WHERE ((published_at IS NOT NULL) AND (superseded_at IS NULL));


--
-- Name: tenants_stripe_connect_account_id_key; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE UNIQUE INDEX tenants_stripe_connect_account_id_key ON registry.tenants USING btree (stripe_connect_account_id) WHERE (stripe_connect_account_id IS NOT NULL);


--
-- Name: theme_pages_page_saved_at_idx; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX theme_pages_page_saved_at_idx ON registry.theme_pages USING btree (page, saved_at DESC);


--
-- Name: waitlist_entries_family_member_id_idx; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX waitlist_entries_family_member_id_idx ON registry.waitlist_entries USING btree (family_member_id);


--
-- Name: waitlist_entries_hold_id_idx; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX waitlist_entries_hold_id_idx ON registry.waitlist_entries USING btree (hold_id);


--
-- Name: waitlist_entries_resource_id_family_member_id_idx; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE UNIQUE INDEX waitlist_entries_resource_id_family_member_id_idx ON registry.waitlist_entries USING btree (resource_id, family_member_id) WHERE (state = ANY (ARRAY['waiting'::text, 'offered'::text]));


--
-- Name: waitlist_entries_resource_id_joined_at_id_idx; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX waitlist_entries_resource_id_joined_at_id_idx ON registry.waitlist_entries USING btree (resource_id, joined_at, id) WHERE (state = 'waiting'::text);


--
-- Name: waitlist_entries_resource_id_lower_idx; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE UNIQUE INDEX waitlist_entries_resource_id_lower_idx ON registry.waitlist_entries USING btree (resource_id, lower(email)) WHERE ((state = ANY (ARRAY['waiting'::text, 'offered'::text])) AND (email IS NOT NULL));


--
-- Name: waitlist_entries_tenant_id_idx; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX waitlist_entries_tenant_id_idx ON registry.waitlist_entries USING btree (tenant_id);


--
-- Name: waitlist_entries_workflow_run_id_idx; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX waitlist_entries_workflow_run_id_idx ON registry.waitlist_entries USING btree (workflow_run_id);


--
-- Name: workflow_run_steps_client_id_person_id_processed_at_idx; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX workflow_run_steps_client_id_person_id_processed_at_idx ON registry.workflow_run_steps USING btree (client_id, person_id, processed_at DESC) WHERE (client_id IS NOT NULL);


--
-- Name: workflow_run_steps_run_id_processed_at_idx; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX workflow_run_steps_run_id_processed_at_idx ON registry.workflow_run_steps USING btree (run_id, processed_at);


--
-- Name: workflow_runs_expr_created_at_idx; Type: INDEX; Schema: registry; Owner: postgres
--

CREATE INDEX workflow_runs_expr_created_at_idx ON registry.workflow_runs USING btree ((((data -> 'user'::text) ->> 'id'::text)), created_at DESC);


--
-- Name: entitlements entitlement_holder_is_offerer; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE TRIGGER entitlement_holder_is_offerer BEFORE INSERT OR UPDATE ON registry.entitlements FOR EACH ROW EXECUTE FUNCTION registry.entitlement_holder_is_offerer();


--
-- Name: entitlements entitlement_one_platform_term; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE TRIGGER entitlement_one_platform_term BEFORE INSERT OR UPDATE ON registry.entitlements FOR EACH ROW EXECUTE FUNCTION registry.entitlement_one_platform_term();


--
-- Name: entitlements entitlement_one_run_right; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE TRIGGER entitlement_one_run_right BEFORE INSERT OR UPDATE ON registry.entitlements FOR EACH ROW EXECUTE FUNCTION registry.entitlement_one_run_right();


--
-- Name: entitlements entitlements_stamp; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE TRIGGER entitlements_stamp BEFORE INSERT OR UPDATE ON registry.entitlements FOR EACH ROW EXECUTE FUNCTION registry.entitlement_stamp();


--
-- Name: entitlements entitlements_subscription_guard; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE TRIGGER entitlements_subscription_guard BEFORE UPDATE ON registry.entitlements FOR EACH ROW EXECUTE FUNCTION registry.entitlement_subscription_guard();


--
-- Name: events events_session_day_has_no_occurrence; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE TRIGGER events_session_day_has_no_occurrence BEFORE UPDATE ON registry.events FOR EACH ROW EXECUTE FUNCTION registry.session_day_has_no_occurrence();


--
-- Name: locations locations_time_zone_known; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE TRIGGER locations_time_zone_known BEFORE INSERT OR UPDATE OF time_zone ON registry.locations FOR EACH ROW EXECUTE FUNCTION registry.locations_time_zone_known();


--
-- Name: metering_events metering_events_append_only; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE TRIGGER metering_events_append_only BEFORE DELETE OR UPDATE ON registry.metering_events FOR EACH ROW EXECUTE FUNCTION registry.metering_events_append_only();


--
-- Name: metering_events metering_events_no_truncate; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE TRIGGER metering_events_no_truncate BEFORE TRUNCATE ON registry.metering_events FOR EACH STATEMENT EXECUTE FUNCTION registry.metering_events_no_truncate();


--
-- Name: offer_version_meters offer_version_meters_guard; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE TRIGGER offer_version_meters_guard BEFORE INSERT OR DELETE OR UPDATE ON registry.offer_version_meters FOR EACH ROW EXECUTE FUNCTION registry.offer_version_meters_guard();


--
-- Name: offer_version_meters offer_version_meters_no_truncate; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE TRIGGER offer_version_meters_no_truncate BEFORE TRUNCATE ON registry.offer_version_meters FOR EACH STATEMENT EXECUTE FUNCTION registry.offer_version_meters_no_truncate();


--
-- Name: offer_version_payment_plans offer_version_payment_plans_immutable; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE TRIGGER offer_version_payment_plans_immutable BEFORE INSERT OR DELETE OR UPDATE ON registry.offer_version_payment_plans FOR EACH ROW EXECUTE FUNCTION registry.offer_version_payment_plan_immutable();


--
-- Name: offer_version_resources offer_version_resources_guard; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE TRIGGER offer_version_resources_guard BEFORE INSERT OR DELETE OR UPDATE ON registry.offer_version_resources FOR EACH ROW EXECUTE FUNCTION registry.offer_version_resource_set_guard();


--
-- Name: offer_version_resources offer_version_resources_no_truncate; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE TRIGGER offer_version_resources_no_truncate BEFORE TRUNCATE ON registry.offer_version_resources FOR EACH STATEMENT EXECUTE FUNCTION registry.offer_version_resources_no_truncate();


--
-- Name: offer_versions offer_versions_immutable; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE TRIGGER offer_versions_immutable BEFORE DELETE OR UPDATE ON registry.offer_versions FOR EACH ROW EXECUTE FUNCTION registry.offer_version_immutable();


--
-- Name: offer_versions offer_versions_instalments_need_missed_payment; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE CONSTRAINT TRIGGER offer_versions_instalments_need_missed_payment AFTER INSERT OR UPDATE OF published_at ON registry.offer_versions DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION registry.offer_version_instalments_need_missed_payment();


--
-- Name: offer_versions offer_versions_keep_platform_offer; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE CONSTRAINT TRIGGER offer_versions_keep_platform_offer AFTER UPDATE OF superseded_at ON registry.offer_versions DEFERRABLE INITIALLY DEFERRED FOR EACH ROW WHEN (((old.superseded_at IS NULL) AND (new.superseded_at IS NOT NULL))) EXECUTE FUNCTION registry.offer_versions_keep_platform_offer();


--
-- Name: offer_versions offer_versions_require_payment_plan; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE CONSTRAINT TRIGGER offer_versions_require_payment_plan AFTER INSERT OR UPDATE OF published_at ON registry.offer_versions DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION registry.offer_version_requires_payment_plan();


--
-- Name: offer_versions offer_versions_require_purchase; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE CONSTRAINT TRIGGER offer_versions_require_purchase AFTER INSERT OR UPDATE OF published_at ON registry.offer_versions DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION registry.offer_version_requires_purchase();


--
-- Name: payments payments_offer_version_stamp; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE TRIGGER payments_offer_version_stamp BEFORE UPDATE OF offer_version_id ON registry.payments FOR EACH ROW EXECUTE FUNCTION registry.payment_offer_version_stamp();


--
-- Name: resources resources_keep_platform_offer_name; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE TRIGGER resources_keep_platform_offer_name AFTER UPDATE OF name ON registry.resources FOR EACH ROW WHEN (((old.name = 'payment processing'::text) AND (new.name IS DISTINCT FROM old.name))) EXECUTE FUNCTION registry.resources_keep_platform_offer_name();


--
-- Name: resources resources_registry_name_key; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE TRIGGER resources_registry_name_key BEFORE INSERT OR UPDATE OF name ON registry.resources FOR EACH ROW EXECUTE FUNCTION registry.resources_name_unique();


--
-- Name: resources resources_session_day_has_no_occurrence; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE TRIGGER resources_session_day_has_no_occurrence BEFORE INSERT OR UPDATE ON registry.resources FOR EACH ROW EXECUTE FUNCTION registry.session_day_has_no_occurrence();


--
-- Name: tenant_domains tenant_domains_updated_at; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE TRIGGER tenant_domains_updated_at BEFORE UPDATE ON registry.tenant_domains FOR EACH ROW EXECUTE FUNCTION registry.tenant_domains_updated_at();


--
-- Name: family_members update_family_members_updated_at; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE TRIGGER update_family_members_updated_at BEFORE UPDATE ON registry.family_members FOR EACH ROW EXECUTE FUNCTION registry.update_updated_at_column();


--
-- Name: message_templates update_message_templates_updated_at; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE TRIGGER update_message_templates_updated_at BEFORE UPDATE ON registry.message_templates FOR EACH ROW EXECUTE FUNCTION registry.update_updated_at_column();


--
-- Name: messages update_messages_updated_at; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE TRIGGER update_messages_updated_at BEFORE UPDATE ON registry.messages FOR EACH ROW EXECUTE FUNCTION registry.update_updated_at_column();


--
-- Name: notifications update_notifications_updated_at; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE TRIGGER update_notifications_updated_at BEFORE UPDATE ON registry.notifications FOR EACH ROW EXECUTE FUNCTION registry.update_updated_at_column();


--
-- Name: payments update_payments_updated_at; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE TRIGGER update_payments_updated_at BEFORE UPDATE ON registry.payments FOR EACH ROW EXECUTE FUNCTION registry.update_updated_at_column();


--
-- Name: program_types update_program_types_updated_at; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE TRIGGER update_program_types_updated_at BEFORE UPDATE ON registry.program_types FOR EACH ROW EXECUTE FUNCTION registry.update_updated_at_column();


--
-- Name: user_preferences update_user_preferences_updated_at; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE TRIGGER update_user_preferences_updated_at BEFORE UPDATE ON registry.user_preferences FOR EACH ROW EXECUTE FUNCTION registry.update_updated_at_column();


--
-- Name: workflows workflow_registry_run_right; Type: TRIGGER; Schema: registry; Owner: postgres
--

CREATE TRIGGER workflow_registry_run_right AFTER INSERT ON registry.workflows FOR EACH ROW EXECUTE FUNCTION registry.workflow_registry_run_right();


--
-- Name: api_keys api_keys_user_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.api_keys
    ADD CONSTRAINT api_keys_user_id_fkey FOREIGN KEY (user_id) REFERENCES registry.users(id) ON DELETE CASCADE;


--
-- Name: entitlement_past_due_invoices entitlement_past_due_invoices_entitlement_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlement_past_due_invoices
    ADD CONSTRAINT entitlement_past_due_invoices_entitlement_id_fkey FOREIGN KEY (entitlement_id) REFERENCES registry.entitlements(id);


--
-- Name: entitlement_refunds entitlement_refunds_entitlement_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlement_refunds
    ADD CONSTRAINT entitlement_refunds_entitlement_id_fkey FOREIGN KEY (entitlement_id) REFERENCES registry.entitlements(id);


--
-- Name: entitlement_refunds entitlement_refunds_payment_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlement_refunds
    ADD CONSTRAINT entitlement_refunds_payment_id_fkey FOREIGN KEY (payment_id) REFERENCES registry.payments(id);


--
-- Name: entitlement_requests entitlement_requests_decided_by_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlement_requests
    ADD CONSTRAINT entitlement_requests_decided_by_fkey FOREIGN KEY (decided_by) REFERENCES registry.users(id);


--
-- Name: entitlement_requests entitlement_requests_entitlement_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlement_requests
    ADD CONSTRAINT entitlement_requests_entitlement_id_fkey FOREIGN KEY (entitlement_id) REFERENCES registry.entitlements(id);


--
-- Name: entitlement_requests entitlement_requests_requested_by_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlement_requests
    ADD CONSTRAINT entitlement_requests_requested_by_fkey FOREIGN KEY (requested_by) REFERENCES registry.users(id);


--
-- Name: entitlement_requests entitlement_requests_workflow_run_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlement_requests
    ADD CONSTRAINT entitlement_requests_workflow_run_id_fkey FOREIGN KEY (workflow_run_id) REFERENCES registry.workflow_runs(id);


--
-- Name: entitlement_units entitlement_units_entitlement_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlement_units
    ADD CONSTRAINT entitlement_units_entitlement_id_fkey FOREIGN KEY (entitlement_id) REFERENCES registry.entitlements(id);


--
-- Name: entitlement_units entitlement_units_resource_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlement_units
    ADD CONSTRAINT entitlement_units_resource_id_fkey FOREIGN KEY (resource_id) REFERENCES registry.resources(id);


--
-- Name: entitlement_uses entitlement_uses_credit_entitlement_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlement_uses
    ADD CONSTRAINT entitlement_uses_credit_entitlement_id_fkey FOREIGN KEY (credit_entitlement_id) REFERENCES registry.entitlements(id);


--
-- Name: entitlement_uses entitlement_uses_entitlement_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlement_uses
    ADD CONSTRAINT entitlement_uses_entitlement_id_fkey FOREIGN KEY (entitlement_id) REFERENCES registry.entitlements(id);


--
-- Name: entitlement_uses entitlement_uses_event_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlement_uses
    ADD CONSTRAINT entitlement_uses_event_id_fkey FOREIGN KEY (event_id) REFERENCES registry.events(id);


--
-- Name: entitlement_uses entitlement_uses_occurrence_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlement_uses
    ADD CONSTRAINT entitlement_uses_occurrence_id_fkey FOREIGN KEY (occurrence_id) REFERENCES registry.resources(id);


--
-- Name: entitlement_uses entitlement_uses_recorded_by_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlement_uses
    ADD CONSTRAINT entitlement_uses_recorded_by_fkey FOREIGN KEY (recorded_by) REFERENCES registry.users(id);


--
-- Name: entitlements entitlements_holder_family_member_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlements
    ADD CONSTRAINT entitlements_holder_family_member_id_fkey FOREIGN KEY (holder_family_member_id) REFERENCES registry.family_members(id);


--
-- Name: entitlements entitlements_holder_tenant_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlements
    ADD CONSTRAINT entitlements_holder_tenant_id_fkey FOREIGN KEY (holder_tenant_id) REFERENCES registry.tenants(id);


--
-- Name: entitlements entitlements_holder_user_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlements
    ADD CONSTRAINT entitlements_holder_user_id_fkey FOREIGN KEY (holder_user_id) REFERENCES registry.users(id);


--
-- Name: entitlements entitlements_offer_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlements
    ADD CONSTRAINT entitlements_offer_fkey FOREIGN KEY (offer_version_id, offer_id) REFERENCES registry.offer_versions(id, offer_id);


--
-- Name: entitlements entitlements_payer_user_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlements
    ADD CONSTRAINT entitlements_payer_user_id_fkey FOREIGN KEY (payer_user_id) REFERENCES registry.users(id);


--
-- Name: entitlements entitlements_payment_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlements
    ADD CONSTRAINT entitlements_payment_id_fkey FOREIGN KEY (payment_id) REFERENCES registry.payments(id);


--
-- Name: entitlements entitlements_payment_plan_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlements
    ADD CONSTRAINT entitlements_payment_plan_fkey FOREIGN KEY (offer_version_id, payment_plan_id, plan_kind) REFERENCES registry.offer_version_payment_plans(offer_version_id, id, kind) MATCH FULL;


--
-- Name: entitlements entitlements_transferred_from_entitlement_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.entitlements
    ADD CONSTRAINT entitlements_transferred_from_entitlement_id_fkey FOREIGN KEY (transferred_from_entitlement_id) REFERENCES registry.entitlements(id);


--
-- Name: events events_location_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.events
    ADD CONSTRAINT events_location_id_fkey FOREIGN KEY (location_id) REFERENCES registry.locations(id);


--
-- Name: events events_project_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.events
    ADD CONSTRAINT events_project_id_fkey FOREIGN KEY (project_id) REFERENCES registry.projects(id);


--
-- Name: events events_session_resource_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.events
    ADD CONSTRAINT events_session_resource_id_fkey FOREIGN KEY (session_resource_id) REFERENCES registry.resources(id);


--
-- Name: events events_teacher_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.events
    ADD CONSTRAINT events_teacher_id_fkey FOREIGN KEY (teacher_id) REFERENCES registry.users(id);


--
-- Name: family_members family_members_family_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.family_members
    ADD CONSTRAINT family_members_family_id_fkey FOREIGN KEY (family_id) REFERENCES registry.users(id);


--
-- Name: projects fk_projects_program_type; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.projects
    ADD CONSTRAINT fk_projects_program_type FOREIGN KEY (program_type_slug) REFERENCES registry.program_types(slug);


--
-- Name: holds holds_resource_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.holds
    ADD CONSTRAINT holds_resource_id_fkey FOREIGN KEY (resource_id) REFERENCES registry.resources(id);


--
-- Name: holds holds_workflow_run_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.holds
    ADD CONSTRAINT holds_workflow_run_id_fkey FOREIGN KEY (workflow_run_id) REFERENCES registry.workflow_runs(id);


--
-- Name: locations locations_contact_person_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.locations
    ADD CONSTRAINT locations_contact_person_id_fkey FOREIGN KEY (contact_person_id) REFERENCES registry.users(id);


--
-- Name: magic_link_tokens magic_link_tokens_user_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.magic_link_tokens
    ADD CONSTRAINT magic_link_tokens_user_id_fkey FOREIGN KEY (user_id) REFERENCES registry.users(id) ON DELETE CASCADE;


--
-- Name: message_recipients message_recipients_message_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.message_recipients
    ADD CONSTRAINT message_recipients_message_id_fkey FOREIGN KEY (message_id) REFERENCES registry.messages(id) ON DELETE CASCADE;


--
-- Name: metering_events metering_events_entitlement_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.metering_events
    ADD CONSTRAINT metering_events_entitlement_id_fkey FOREIGN KEY (entitlement_id) REFERENCES registry.entitlements(id);


--
-- Name: metering_events metering_events_holder_tenant_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.metering_events
    ADD CONSTRAINT metering_events_holder_tenant_id_fkey FOREIGN KEY (holder_tenant_id) REFERENCES registry.tenants(id);


--
-- Name: metering_events metering_events_resource_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.metering_events
    ADD CONSTRAINT metering_events_resource_id_fkey FOREIGN KEY (resource_id) REFERENCES registry.resources(id);


--
-- Name: notifications notifications_user_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.notifications
    ADD CONSTRAINT notifications_user_id_fkey FOREIGN KEY (user_id) REFERENCES registry.users(id);


--
-- Name: oauth_authorization_codes oauth_authorization_codes_client_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.oauth_authorization_codes
    ADD CONSTRAINT oauth_authorization_codes_client_id_fkey FOREIGN KEY (client_id) REFERENCES registry.oauth_clients(id) ON DELETE CASCADE;


--
-- Name: oauth_authorization_codes oauth_authorization_codes_user_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.oauth_authorization_codes
    ADD CONSTRAINT oauth_authorization_codes_user_id_fkey FOREIGN KEY (user_id) REFERENCES registry.users(id) ON DELETE CASCADE;


--
-- Name: oauth_tokens oauth_tokens_client_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.oauth_tokens
    ADD CONSTRAINT oauth_tokens_client_id_fkey FOREIGN KEY (client_id) REFERENCES registry.oauth_clients(id) ON DELETE CASCADE;


--
-- Name: oauth_tokens oauth_tokens_user_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.oauth_tokens
    ADD CONSTRAINT oauth_tokens_user_id_fkey FOREIGN KEY (user_id) REFERENCES registry.users(id) ON DELETE CASCADE;


--
-- Name: offer_version_meters offer_version_meters_offer_version_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.offer_version_meters
    ADD CONSTRAINT offer_version_meters_offer_version_id_fkey FOREIGN KEY (offer_version_id) REFERENCES registry.offer_versions(id) ON DELETE CASCADE;


--
-- Name: offer_version_payment_plans offer_version_payment_plans_offer_version_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.offer_version_payment_plans
    ADD CONSTRAINT offer_version_payment_plans_offer_version_id_fkey FOREIGN KEY (offer_version_id) REFERENCES registry.offer_versions(id) ON DELETE CASCADE;


--
-- Name: offer_version_resources offer_version_resources_offer_version_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.offer_version_resources
    ADD CONSTRAINT offer_version_resources_offer_version_id_fkey FOREIGN KEY (offer_version_id) REFERENCES registry.offer_versions(id) ON DELETE CASCADE;


--
-- Name: offer_version_resources offer_version_resources_resource_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.offer_version_resources
    ADD CONSTRAINT offer_version_resources_resource_id_fkey FOREIGN KEY (resource_id) REFERENCES registry.resources(id);


--
-- Name: offer_versions offer_versions_class_project_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.offer_versions
    ADD CONSTRAINT offer_versions_class_project_id_fkey FOREIGN KEY (class_project_id) REFERENCES registry.projects(id);


--
-- Name: offer_versions offer_versions_offer_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.offer_versions
    ADD CONSTRAINT offer_versions_offer_id_fkey FOREIGN KEY (offer_id) REFERENCES registry.offers(id);


--
-- Name: offer_versions offer_versions_resource_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.offer_versions
    ADD CONSTRAINT offer_versions_resource_id_fkey FOREIGN KEY (resource_id) REFERENCES registry.resources(id);


--
-- Name: passkeys passkeys_user_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.passkeys
    ADD CONSTRAINT passkeys_user_id_fkey FOREIGN KEY (user_id) REFERENCES registry.users(id) ON DELETE CASCADE;


--
-- Name: payments payments_entitlement_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.payments
    ADD CONSTRAINT payments_entitlement_id_fkey FOREIGN KEY (entitlement_id) REFERENCES registry.entitlements(id);


--
-- Name: payments payments_offer_version_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.payments
    ADD CONSTRAINT payments_offer_version_id_fkey FOREIGN KEY (offer_version_id) REFERENCES registry.offer_versions(id);


--
-- Name: payments payments_user_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.payments
    ADD CONSTRAINT payments_user_id_fkey FOREIGN KEY (user_id) REFERENCES registry.users(id);


--
-- Name: platform_settings platform_settings_updated_by_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.platform_settings
    ADD CONSTRAINT platform_settings_updated_by_fkey FOREIGN KEY (updated_by) REFERENCES registry.users(id);


--
-- Name: resources resources_event_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.resources
    ADD CONSTRAINT resources_event_id_fkey FOREIGN KEY (event_id) REFERENCES registry.events(id);


--
-- Name: subscription_events subscription_events_tenant_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.subscription_events
    ADD CONSTRAINT subscription_events_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES registry.tenants(id);


--
-- Name: tenant_brands tenant_brands_tenant_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.tenant_brands
    ADD CONSTRAINT tenant_brands_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES registry.tenants(id) ON DELETE CASCADE;


--
-- Name: tenant_domains tenant_domains_tenant_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.tenant_domains
    ADD CONSTRAINT tenant_domains_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES registry.tenants(id) ON DELETE CASCADE;


--
-- Name: tenant_profiles tenant_profiles_tenant_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.tenant_profiles
    ADD CONSTRAINT tenant_profiles_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES registry.tenants(id);


--
-- Name: tenant_users tenant_users_tenant_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.tenant_users
    ADD CONSTRAINT tenant_users_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES registry.tenants(id);


--
-- Name: tenant_users tenant_users_user_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.tenant_users
    ADD CONSTRAINT tenant_users_user_id_fkey FOREIGN KEY (user_id) REFERENCES registry.users(id);


--
-- Name: user_preferences user_preferences_user_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.user_preferences
    ADD CONSTRAINT user_preferences_user_id_fkey FOREIGN KEY (user_id) REFERENCES registry.users(id);


--
-- Name: user_profiles user_profiles_user_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.user_profiles
    ADD CONSTRAINT user_profiles_user_id_fkey FOREIGN KEY (user_id) REFERENCES registry.users(id);


--
-- Name: waitlist_entries waitlist_entries_family_member_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.waitlist_entries
    ADD CONSTRAINT waitlist_entries_family_member_id_fkey FOREIGN KEY (family_member_id) REFERENCES registry.family_members(id);


--
-- Name: waitlist_entries waitlist_entries_hold_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.waitlist_entries
    ADD CONSTRAINT waitlist_entries_hold_id_fkey FOREIGN KEY (hold_id) REFERENCES registry.holds(id);


--
-- Name: waitlist_entries waitlist_entries_payer_user_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.waitlist_entries
    ADD CONSTRAINT waitlist_entries_payer_user_id_fkey FOREIGN KEY (payer_user_id) REFERENCES registry.users(id);


--
-- Name: waitlist_entries waitlist_entries_resource_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.waitlist_entries
    ADD CONSTRAINT waitlist_entries_resource_id_fkey FOREIGN KEY (resource_id) REFERENCES registry.resources(id);


--
-- Name: waitlist_entries waitlist_entries_tenant_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.waitlist_entries
    ADD CONSTRAINT waitlist_entries_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES registry.tenants(id);


--
-- Name: waitlist_entries waitlist_entries_workflow_run_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.waitlist_entries
    ADD CONSTRAINT waitlist_entries_workflow_run_id_fkey FOREIGN KEY (workflow_run_id) REFERENCES registry.workflow_runs(id);


--
-- Name: webhook_events webhook_events_tenant_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.webhook_events
    ADD CONSTRAINT webhook_events_tenant_id_fkey FOREIGN KEY (tenant_id) REFERENCES registry.tenants(id) ON DELETE SET NULL;


--
-- Name: workflow_run_steps workflow_run_steps_run_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.workflow_run_steps
    ADD CONSTRAINT workflow_run_steps_run_id_fkey FOREIGN KEY (run_id) REFERENCES registry.workflow_runs(id) ON DELETE CASCADE;


--
-- Name: workflow_runs workflow_runs_continuation_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.workflow_runs
    ADD CONSTRAINT workflow_runs_continuation_id_fkey FOREIGN KEY (continuation_id) REFERENCES registry.workflow_runs(id);


--
-- Name: workflow_runs workflow_runs_latest_step_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.workflow_runs
    ADD CONSTRAINT workflow_runs_latest_step_id_fkey FOREIGN KEY (latest_step_id) REFERENCES registry.workflow_steps(id);


--
-- Name: workflow_runs workflow_runs_user_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.workflow_runs
    ADD CONSTRAINT workflow_runs_user_id_fkey FOREIGN KEY (user_id) REFERENCES registry.users(id);


--
-- Name: workflow_runs workflow_runs_workflow_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.workflow_runs
    ADD CONSTRAINT workflow_runs_workflow_id_fkey FOREIGN KEY (workflow_id) REFERENCES registry.workflows(id);


--
-- Name: workflow_steps workflow_steps_depends_on_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.workflow_steps
    ADD CONSTRAINT workflow_steps_depends_on_fkey FOREIGN KEY (depends_on) REFERENCES registry.workflow_steps(id) ON UPDATE SET NULL ON DELETE CASCADE;


--
-- Name: workflow_steps workflow_steps_outcome_definition_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.workflow_steps
    ADD CONSTRAINT workflow_steps_outcome_definition_id_fkey FOREIGN KEY (outcome_definition_id) REFERENCES registry.outcome_definitions(id);


--
-- Name: workflow_steps workflow_steps_template_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.workflow_steps
    ADD CONSTRAINT workflow_steps_template_id_fkey FOREIGN KEY (template_id) REFERENCES registry.templates(id);


--
-- Name: workflow_steps workflow_steps_workflow_id_fkey; Type: FK CONSTRAINT; Schema: registry; Owner: postgres
--

ALTER TABLE ONLY registry.workflow_steps
    ADD CONSTRAINT workflow_steps_workflow_id_fkey FOREIGN KEY (workflow_id) REFERENCES registry.workflows(id);


--
-- Name: changes changes_project_fkey; Type: FK CONSTRAINT; Schema: sqitch; Owner: postgres
--

ALTER TABLE ONLY sqitch.changes
    ADD CONSTRAINT changes_project_fkey FOREIGN KEY (project) REFERENCES sqitch.projects(project) ON UPDATE CASCADE;


--
-- Name: dependencies dependencies_change_id_fkey; Type: FK CONSTRAINT; Schema: sqitch; Owner: postgres
--

ALTER TABLE ONLY sqitch.dependencies
    ADD CONSTRAINT dependencies_change_id_fkey FOREIGN KEY (change_id) REFERENCES sqitch.changes(change_id) ON UPDATE CASCADE ON DELETE CASCADE;


--
-- Name: dependencies dependencies_dependency_id_fkey; Type: FK CONSTRAINT; Schema: sqitch; Owner: postgres
--

ALTER TABLE ONLY sqitch.dependencies
    ADD CONSTRAINT dependencies_dependency_id_fkey FOREIGN KEY (dependency_id) REFERENCES sqitch.changes(change_id) ON UPDATE CASCADE;


--
-- Name: events events_project_fkey; Type: FK CONSTRAINT; Schema: sqitch; Owner: postgres
--

ALTER TABLE ONLY sqitch.events
    ADD CONSTRAINT events_project_fkey FOREIGN KEY (project) REFERENCES sqitch.projects(project) ON UPDATE CASCADE;


--
-- Name: tags tags_change_id_fkey; Type: FK CONSTRAINT; Schema: sqitch; Owner: postgres
--

ALTER TABLE ONLY sqitch.tags
    ADD CONSTRAINT tags_change_id_fkey FOREIGN KEY (change_id) REFERENCES sqitch.changes(change_id) ON UPDATE CASCADE;


--
-- Name: tags tags_project_fkey; Type: FK CONSTRAINT; Schema: sqitch; Owner: postgres
--

ALTER TABLE ONLY sqitch.tags
    ADD CONSTRAINT tags_project_fkey FOREIGN KEY (project) REFERENCES sqitch.projects(project) ON UPDATE CASCADE;


--
-- PostgreSQL database dump complete
--


