-- ABOUTME: Reverts offer-version-meters: drops meters, the allowance check and resources.limits from every schema.
-- ABOUTME: Refuses while any version has a meter or allowance, or any resource a limit, since dropping them would lose what was sold.

-- Revert registry:offer-version-meters from pg

BEGIN;

SET client_min_messages = 'warning';

DO $$
DECLARE
    s name;
    n bigint;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.offer_version_meters', s)) IS NULL;
        EXECUTE format($f$
            SELECT (SELECT count(*) FROM %1$I.offer_version_meters)
                 + (SELECT count(*) FROM %1$I.offer_versions WHERE policies ? 'allowances')
                 + (SELECT count(*) FROM %1$I.resources WHERE limits <> '[]')
        $f$, s) INTO n;
        IF n > 0 THEN
            RAISE EXCEPTION 'cannot revert offer-version-meters: schema % has meters, allowances or limits', s;
        END IF;
        EXECUTE format('DROP TABLE %I.offer_version_meters', s);
        EXECUTE format('ALTER TABLE %I.offer_versions DROP CONSTRAINT offer_versions_allowances_shape', s);
        EXECUTE format('ALTER TABLE %I.resources DROP CONSTRAINT resources_limits_shape, DROP COLUMN limits', s);
        -- A tenant cloned since deploy carries its own copies of the functions.
        IF s != 'registry' THEN
            EXECUTE format('DROP FUNCTION IF EXISTS %I.offer_version_meters_guard()', s);
            EXECUTE format('DROP FUNCTION IF EXISTS %I.offer_version_meters_no_truncate()', s);
            EXECUTE format('DROP FUNCTION IF EXISTS %I.metering_limits_ok(jsonb, text)', s);
        END IF;
    END LOOP;
END $$;

DROP FUNCTION registry.offer_version_meters_guard();
DROP FUNCTION registry.offer_version_meters_no_truncate();
DROP FUNCTION registry.metering_limits_ok(jsonb, text);

COMMIT;
