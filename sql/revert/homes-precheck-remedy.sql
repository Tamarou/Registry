-- ABOUTME: Revert the homes pre-check's remedy notices, which wrote nothing, so there is nothing to undo.
-- ABOUTME: Changes no row and no structure in any schema.

-- Revert registry:homes-precheck-remedy from pg

BEGIN;

-- The deploy only read rows and raised NOTICEs; it left no data or object behind.

COMMIT;
