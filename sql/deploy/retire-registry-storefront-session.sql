-- ABOUTME: Deletes registry's storefront project tiny-art-empire and its registration event, and strips the unused enrollment_rules and default_price keys from registry's program types.
-- ABOUTME: Registry only: tenants never held these rows, and a tenant's own project of that slug is its own.

-- Deploy registry:retire-registry-storefront-session to pg
-- requires: drop-old-after-school-tables

BEGIN;

SET client_min_messages = 'warning';

-- seed-registry-storefront-v2 wrote a "Get Started Today" session, this project and
-- its one registration event, in registry only; the session went with Task 46's
-- table drop. The 'online' location and the 'system' user stay: other rows may
-- name them. A foreign key from a surviving table to the event or project (a
-- booking, a resource) fails this deploy loudly rather than being cascaded.
DELETE FROM registry.events
 WHERE project_id IN (SELECT id FROM registry.projects WHERE slug = 'tiny-art-empire');
DELETE FROM registry.projects WHERE slug = 'tiny-art-empire';

-- Nothing reads these keys, and signup copies registry's program types into every
-- new tenant, so they go from the source. Tenants already signed up keep their copy.
UPDATE registry.program_types SET config = config - 'enrollment_rules' - 'default_price'
 WHERE jsonb_exists_any(config, ARRAY['enrollment_rules', 'default_price']);

COMMIT;
