-- ABOUTME: Revert is a no-op: the removed workflow is rebuilt by `workflow import` from its YAML, and the old one-step copy should not return.
-- ABOUTME: Kept so the plan reverts cleanly past this change.

-- Revert registry:rebuild-stale-location-management from pg

BEGIN;

COMMIT;
