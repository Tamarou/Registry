-- ABOUTME: A resource name is unique among registry's resources, which the platform's rights and allowances are found by.
-- ABOUTME: A trigger, not a UNIQUE constraint: clone_schema copies constraints into every studio, whose own resources may share a name.

-- Deploy registry:registry-resource-names-unique to pg
-- requires: entitlement-schedule-kinds-listed

BEGIN;

SET client_min_messages = 'warning';

DO $$
DECLARE
    dup text;
BEGIN
    SELECT name INTO dup FROM registry.resources GROUP BY name HAVING count(*) > 1 LIMIT 1;
    IF dup IS NOT NULL THEN
        RAISE EXCEPTION 'registry-resource-names-unique: registry has more than one resource named %; rename all but one and deploy again', dup;
    END IF;
END $$;

-- clone_schema copies this function and trigger into each studio with the
-- schema prefix stripped; there TG_TABLE_SCHEMA is not 'registry' and it does nothing.
CREATE FUNCTION registry.resources_name_unique() RETURNS trigger AS $t$
BEGIN
    IF TG_TABLE_SCHEMA = 'registry' THEN
        -- Two inserts of one name take turns, so the second sees the first.
        PERFORM pg_advisory_xact_lock(hashtextextended('registry.resources:' || NEW.name, 0));
        IF EXISTS (SELECT 1 FROM registry.resources r WHERE r.name = NEW.name AND r.id <> NEW.id) THEN
            RAISE EXCEPTION 'duplicate key value violates unique constraint "resources_registry_name_key": registry already has a resource named "%"', NEW.name
                USING ERRCODE = 'unique_violation';
        END IF;
    END IF;
    RETURN NEW;
END;
$t$ LANGUAGE plpgsql;

CREATE TRIGGER resources_registry_name_key
    BEFORE INSERT OR UPDATE OF name ON registry.resources
    FOR EACH ROW EXECUTE FUNCTION registry.resources_name_unique();

COMMIT;
