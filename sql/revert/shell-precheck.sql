-- ABOUTME: Revert the shell pre-check: its stamps are left, each naming its own row's content, as an import would write.
-- ABOUTME: Changes no row and no structure in any schema.

-- Revert registry:shell-precheck from pg

BEGIN;

-- The deploy wrote only stamps on unedited tenant copies. A stamp that names its
-- row's content marks the row unedited, which it is; the previous metadata is
-- not kept, and a release before this change reads the stamp the same way.

COMMIT;
