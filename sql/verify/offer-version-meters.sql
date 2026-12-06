-- ABOUTME: Verify every schema with offer versions has the meters table and its guards, the allowance check and resources.limits.
-- ABOUTME: Without them a published version's meters could change, or a limit be stored in a shape nothing can read.

-- Verify registry:offer-version-meters on pg

BEGIN;

DO $$
DECLARE
    s name;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.offer_versions', s)) IS NULL;
        IF to_regclass(format('%I.offer_version_meters', s)) IS NULL
           OR NOT EXISTS (SELECT 1 FROM pg_trigger
                           WHERE tgrelid = to_regclass(format('%I.offer_version_meters', s))
                             AND tgname = 'offer_version_meters_guard')
           OR NOT EXISTS (SELECT 1 FROM pg_trigger
                           WHERE tgrelid = to_regclass(format('%I.offer_version_meters', s))
                             AND tgname = 'offer_version_meters_no_truncate')
           OR NOT EXISTS (SELECT 1 FROM pg_constraint
                           WHERE conrelid = to_regclass(format('%I.offer_versions', s))
                             AND conname = 'offer_versions_allowances_shape')
           OR NOT EXISTS (SELECT 1 FROM pg_constraint
                           WHERE conrelid = to_regclass(format('%I.resources', s))
                             AND conname = 'resources_limits_shape')
        THEN
            RAISE EXCEPTION 'schema % lacks the offer version meters, the allowance check or resources.limits', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
