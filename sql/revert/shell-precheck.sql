-- ABOUTME: Revert the shell pre-check, which wrote nothing, so there is nothing to undo.
-- ABOUTME: Changes no row and no structure in any schema.

-- Revert registry:shell-precheck from pg

BEGIN;

-- The deploy only read rows and raised; it left no data or object behind.

COMMIT;
