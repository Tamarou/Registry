-- Revert registry:platform-term-trigger-isolation-note from pg

BEGIN;

COMMENT ON FUNCTION registry.entitlement_one_platform_term() IS NULL;

COMMIT;
