-- ABOUTME: Verify registry's resources are guarded against a repeated name.
-- ABOUTME: Read from the catalog.

-- Verify registry:registry-resource-names-unique on pg

BEGIN;

SELECT 1/count(*) FROM pg_trigger
 WHERE tgrelid = 'registry.resources'::regclass AND tgname = 'resources_registry_name_key';

ROLLBACK;
