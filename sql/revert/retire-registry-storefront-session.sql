-- ABOUTME: Puts back registry's tiny-art-empire project, its registration event and the online location, as seed-registry-storefront-v2 wrote them.
-- ABOUTME: Registry only, not tenants; the "Get Started Today" session is not restored (its table comes back empty with drop-old-after-school-tables' revert).

-- Revert registry:retire-registry-storefront-session from pg
--
-- The rows are fixed seed data, so they are restored exactly (new ids and
-- timestamps aside); it is the same insert seed-registry-storefront-v2 made,
-- minus the session, which this revert runs too early to have a table for.
-- Tenants are not touched: the seed only ever wrote registry.

BEGIN;

SET client_min_messages = 'warning';

-- time_zone is required now; location-time-zone gave this row America/New_York.
INSERT INTO registry.locations (name, slug, address_info, time_zone)
VALUES ('Online', 'online', '{"type": "virtual"}'::jsonb, 'America/New_York')
ON CONFLICT (slug) DO NOTHING;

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

COMMIT;
