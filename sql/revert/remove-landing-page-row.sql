-- ABOUTME: Revert remove-landing-page-row by writing nothing back: nothing rendered the deleted row.
-- ABOUTME: A release that still has the page's file writes the row again when it imports its templates.

-- Revert registry:remove-landing-page-row from pg

BEGIN;

-- The row was a copy of the file, and the deploy kept it if a registry workflow
-- step pointed to it.

COMMIT;
