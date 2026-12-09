-- ABOUTME: Drop the rule that registry's resource names are unique.
-- ABOUTME: Two registry resources may then share a name, and the platform's rights found by name become ambiguous.

-- Revert registry:registry-resource-names-unique from pg

BEGIN;

DROP TRIGGER IF EXISTS resources_registry_name_key ON registry.resources;
DROP FUNCTION IF EXISTS registry.resources_name_unique();

COMMIT;
