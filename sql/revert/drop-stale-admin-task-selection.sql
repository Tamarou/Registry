-- ABOUTME: Revert is a no-op: the deleted step named a class that no longer exists, so restoring it would only break the dashboard again.
-- ABOUTME: Kept so the plan reverts cleanly past this change.

-- Revert registry:drop-stale-admin-task-selection from pg

BEGIN;

COMMIT;
