-- ABOUTME: Deletes registry's storefront project tiny-art-empire, its registration event and the virtual online location they used.
-- ABOUTME: Done in registry and every tenant schema; the landing page links to tenant-signup and no code reads that project.

-- Deploy registry:retire-registry-storefront-session to pg
-- requires: drop-old-after-school-tables

BEGIN;

SET client_min_messages = 'warning';

-- seed-registry-storefront-v2 wrote a "Get Started Today" session, this project,
-- its one registration event and an 'online' location for it. The session went
-- with Task 46's table drop. The 'system' user stays: users are identities other
-- rows may name. A foreign key from a surviving table to the event or project
-- (a booking, a resource) fails this deploy loudly rather than being cascaded.
DO $$
DECLARE
    s name;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.projects', s)) IS NULL;
        EXECUTE format($f$
            DELETE FROM %1$I.events
             WHERE project_id IN (SELECT id FROM %1$I.projects WHERE slug = 'tiny-art-empire')
        $f$, s);
        EXECUTE format($f$DELETE FROM %1$I.projects WHERE slug = 'tiny-art-empire'$f$, s);
        EXECUTE format($f$
            DELETE FROM %1$I.locations l
             WHERE l.slug = 'online' AND l.address_info = '{"type": "virtual"}'::jsonb
               AND NOT EXISTS (SELECT 1 FROM %1$I.events e WHERE e.location_id = l.id)
        $f$, s);
    END LOOP;
END $$;

COMMIT;
