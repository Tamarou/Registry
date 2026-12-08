-- ABOUTME: Reverts metering-events: drops the ledger from every schema and registry's new studio signup rights.
-- ABOUTME: Refuses while a use is recorded, since dropping the table would lose it.

-- Revert registry:metering-events from pg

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
        CONTINUE WHEN to_regclass(format('%I.metering_events', s)) IS NULL;
        EXECUTE format('SELECT count(*) FROM %I.metering_events', s) INTO n;
        IF n > 0 THEN
            RAISE EXCEPTION 'cannot revert metering-events: schema % records uses', s;
        END IF;
        EXECUTE format('DROP TABLE %I.metering_events', s);
        -- A tenant cloned since deploy carries its own copy of the function.
        IF s != 'registry' THEN
            EXECUTE format('DROP FUNCTION IF EXISTS %I.metering_events_append_only()', s);
            EXECUTE format('DROP FUNCTION IF EXISTS %I.metering_events_no_truncate()', s);
        END IF;
    END LOOP;
END $$;

DROP FUNCTION registry.metering_events_append_only();
DROP FUNCTION registry.metering_events_no_truncate();

-- Another holder's entitlement is a sale: refuse loudly, never delete it.
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM registry.entitlements
                WHERE offer_version_id = md5('metering-events/version')::uuid
                  AND id <> md5('metering-events/entitlement')::uuid) THEN
        RAISE EXCEPTION 'cannot revert metering-events: an entitlement other than the seed''s '
                        'is held under the new studio signup offer version';
    END IF;
END $$;

DELETE FROM registry.entitlements WHERE id = md5('metering-events/entitlement')::uuid;

-- Published versions are append-only; the seed's own is the one exception.
ALTER TABLE registry.offer_versions DISABLE TRIGGER offer_versions_immutable;
DELETE FROM registry.offer_versions WHERE id = md5('metering-events/version')::uuid;
ALTER TABLE registry.offer_versions ENABLE TRIGGER offer_versions_immutable;

DELETE FROM registry.offers    WHERE id = md5('metering-events/offer')::uuid;
DELETE FROM registry.resources WHERE id = md5('metering-events/new-studio-signup')::uuid;

COMMIT;
