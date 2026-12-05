-- ABOUTME: Puts back registry's tiny-art-empire project and registration event, and the enrollment_rules the program-types migration seeded.
-- ABOUTME: Registry only; the "Get Started Today" session is not restored (its table comes back empty with drop-old-after-school-tables' revert).

-- Revert registry:retire-registry-storefront-session from pg
--
-- The rows are fixed seed data, so they are restored as seed-registry-storefront-v2
-- wrote them (new ids and timestamps aside), minus the session, which this
-- revert runs too early to have a table for. Tenants are not touched: the seed
-- only ever wrote registry. default_price was never in a program type's config,
-- so only enrollment_rules comes back, and only on the two types that had it.

BEGIN;

SET client_min_messages = 'warning';

INSERT INTO registry.projects (name, slug, notes, metadata)
VALUES (
    'Tiny Art Empire',
    'tiny-art-empire',
    'Start your own art education business. Create programs, manage enrollments, accept payments — all in one platform.',
    '{"registration_workflow": "tenant-signup"}'::jsonb
)
ON CONFLICT (slug) DO NOTHING;

INSERT INTO registry.events (time, duration, location_id, project_id, teacher_id, capacity, event_type, status)
SELECT TIMESTAMPTZ '2026-01-01 00:00:00+00', 0, l.id, p.id, u.id, 999999, 'registration', 'published'
  FROM registry.projects p, registry.locations l, registry.users u
 WHERE p.slug = 'tiny-art-empire' AND l.slug = 'online' AND u.username = 'system'
   AND NOT EXISTS (SELECT 1 FROM registry.events e WHERE e.project_id = p.id);

UPDATE registry.program_types
   SET config = config || '{"enrollment_rules": {"same_session_for_siblings": true}}'::jsonb
 WHERE slug = 'afterschool' AND NOT jsonb_exists(config, 'enrollment_rules');
UPDATE registry.program_types
   SET config = config || '{"enrollment_rules": {"same_session_for_siblings": false}}'::jsonb
 WHERE slug = 'summer-camp' AND NOT jsonb_exists(config, 'enrollment_rules');

COMMIT;
