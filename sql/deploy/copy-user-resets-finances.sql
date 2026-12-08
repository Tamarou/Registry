-- ABOUTME: copy_user resets the finances flag in the copy, so a grant in one studio never follows a person into another.
-- ABOUTME: The function is otherwise unchanged from fix-clone-schema-identifier-quoting.

-- Deploy registry:copy-user-resets-finances to pg
-- requires: users-finances

BEGIN;

SET client_min_messages = 'warning';
SET search_path TO registry, public;

CREATE OR REPLACE FUNCTION registry.copy_user(
    dest_schema text,
    user_id uuid,
    source_schema text DEFAULT 'registry'
) RETURNS void AS
$BODY$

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

$BODY$
LANGUAGE plpgsql VOLATILE
COST 100;

COMMIT;
