-- ABOUTME: tenant-storefront's first step returns to no metadata where it holds exactly the deployed family home, in registry and every tenant schema.
-- ABOUTME: A copy skipped at deploy, or edited since (an operator's menu), differs from the deployed home and is left as it is.

-- Revert registry:storefront-family-home from pg

BEGIN;

SET client_min_messages = 'warning';

-- The value the deploy wrote, repeated here so the revert matches only it.
CREATE FUNCTION pg_temp.storefront_family_home() RETURNS jsonb LANGUAGE sql IMMUTABLE AS $f$
    SELECT $json${
        "home_for": ["parent", "student"],
        "home_rank": 10,
        "menu": [
            {"slug": "session-checkout",   "label": "Register for a program", "group": "Book"},
            {"slug": "in-studio-booking",  "label": "Book a class",           "group": "Book"},
            {"slug": "entitlement-change", "label": "Change a booking",       "group": "My bookings"},
            {"slug": "entitlement-refund", "label": "Drop a booking",         "group": "My bookings"}
        ]
    }$json$::jsonb
$f$;

DO $$
DECLARE
    s name;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.workflows', s)) IS NULL
                   OR to_regclass(format('%I.workflow_steps', s)) IS NULL;
        EXECUTE format($f$
            UPDATE %1$I.workflow_steps st SET metadata = NULL
              FROM %1$I.workflows w
             WHERE w.id = st.workflow_id AND w.slug = 'tenant-storefront' AND st.slug = w.first_step
               AND st.metadata = pg_temp.storefront_family_home()
        $f$, s);
    END LOOP;
END $$;

COMMIT;
