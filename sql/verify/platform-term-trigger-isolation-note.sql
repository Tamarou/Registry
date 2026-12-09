-- Verify registry:platform-term-trigger-isolation-note on pg

BEGIN;

SELECT 1 / (obj_description('registry.entitlement_one_platform_term()'::regprocedure, 'pg_proc') LIKE '%READ COMMITTED%')::int;

ROLLBACK;
