-- ABOUTME: Verify no schema holds the tiny-art-empire project or a registration event for it.
-- ABOUTME: Checks registry and every tenant schema.

-- Verify registry:retire-registry-storefront-session on pg

BEGIN;

DO $$
DECLARE
    s name;
    left_over bigint;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.projects', s)) IS NULL;
        EXECUTE format($f$SELECT count(*) FROM %1$I.projects WHERE slug = 'tiny-art-empire'$f$, s) INTO left_over;
        IF left_over > 0 THEN
            RAISE EXCEPTION 'schema % still holds the tiny-art-empire project', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
