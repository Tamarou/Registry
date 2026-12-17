-- ABOUTME: Revert remove-old-layout-rows by writing nothing back: the deleted rows were copies of files.
-- ABOUTME: A release that has the old layouts reads them from its files, and its template import writes the rows again.

-- Revert registry:remove-old-layout-rows from pg

BEGIN;

-- The rows held what templates/layouts/{dashboard,default,teacher}.html.ep held.
-- A release with those files renders them from disk when no row is found.

COMMIT;
