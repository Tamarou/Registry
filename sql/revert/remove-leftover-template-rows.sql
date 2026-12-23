-- ABOUTME: Revert remove-leftover-template-rows by writing nothing back: nothing rendered the deleted rows.
-- ABOUTME: A release that still has one of the pages reads it from its file, and its template import writes the row again.

-- Revert registry:remove-leftover-template-rows from pg

BEGIN;

-- The rows were copies of files the release before this one had already
-- dropped, and the deploy kept any that a registry workflow used.

COMMIT;
