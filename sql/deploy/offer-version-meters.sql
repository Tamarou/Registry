-- ABOUTME: Meters on an offer version, and the allowance and limit shapes: offer_version_meters, offer_versions allowances, resources.limits.
-- ABOUTME: In registry and every tenant schema; a version's meters are frozen at publish, and one function checks both limit shapes.

-- Deploy registry:offer-version-meters to pg
-- requires: metering-backfill

BEGIN;

SET client_min_messages = 'warning';

-- Whether $1 is a list of limits of the given scope. 'holder' entries are a
-- version's allowances; 'everyone' entries are a resource's limits. Shape
-- only: which condition kinds an allowance may be lifted by is OfferVersion's
-- vocabulary, checked there.
CREATE FUNCTION registry.metering_limits_ok(entries jsonb, scope text) RETURNS boolean AS $f$
DECLARE
    e jsonb;
    c jsonb;
    keys text[];
BEGIN
    IF scope NOT IN ('holder', 'everyone') THEN
        RAISE EXCEPTION 'metering_limits_ok: scope is holder or everyone, not %', scope;
    END IF;
    IF jsonb_typeof(entries) IS DISTINCT FROM 'array' THEN RETURN false; END IF;
    FOR e IN SELECT jsonb_array_elements(entries) LOOP
        IF jsonb_typeof(e) <> 'object' THEN RETURN false; END IF;
        SELECT array_agg(k) INTO keys FROM jsonb_object_keys(e) k;
        -- units are a whole number, as the counts they are compared with
        IF jsonb_typeof(e->'units') IS DISTINCT FROM 'number' OR e->>'units' !~ '^[0-9]{1,9}$' THEN
            RETURN false;
        END IF;
        IF scope = 'holder' THEN
            IF NOT keys <@ ARRAY['resource', 'labels', 'units', 'lifted_by'] THEN RETURN false; END IF;
            IF jsonb_typeof(e->'resource') IS DISTINCT FROM 'string' OR e->>'resource' = '' THEN RETURN false; END IF;
            IF e ? 'labels' THEN
                IF jsonb_typeof(e->'labels') <> 'object' THEN RETURN false; END IF;
                IF EXISTS (SELECT 1 FROM jsonb_each(e->'labels') l
                            WHERE jsonb_typeof(l.value) NOT IN ('string', 'number', 'boolean')) THEN RETURN false; END IF;
            END IF;
            IF e ? 'lifted_by' THEN
                IF jsonb_typeof(e->'lifted_by') <> 'array' THEN RETURN false; END IF;
                FOR c IN SELECT jsonb_array_elements(e->'lifted_by') LOOP
                    IF jsonb_typeof(c) <> 'object' OR jsonb_typeof(c->'kind') IS DISTINCT FROM 'string' THEN
                        RETURN false;
                    END IF;
                END LOOP;
            END IF;
        ELSE
            IF NOT keys <@ ARRAY['meter', 'counts', 'period', 'units', 'when_full', 'offer_hold_hours'] THEN RETURN false; END IF;
            IF e->>'meter' IS NULL OR e->>'meter' NOT IN ('email_sends', 'workflow_runs', 'tenant_signups') THEN RETURN false; END IF;
            IF e->'counts' IS DISTINCT FROM '"everyone"'::jsonb THEN RETURN false; END IF;
            IF e->>'when_full' IS NULL OR e->>'when_full' NOT IN ('refuse', 'waitlist') THEN RETURN false; END IF;
            -- absent period is all time
            IF e ? 'period' THEN
                IF jsonb_typeof(e->'period') <> 'object' THEN RETURN false; END IF;
                IF (SELECT array_agg(k ORDER BY k) FROM jsonb_object_keys(e->'period') k) IS DISTINCT FROM ARRAY['kind', 'zone']
                   OR e->'period'->'kind' IS DISTINCT FROM '"day"'::jsonb
                   OR jsonb_typeof(e->'period'->'zone') IS DISTINCT FROM 'string'
                   OR NOT EXISTS (SELECT 1 FROM pg_timezone_names z WHERE z.name = e->'period'->>'zone')
                THEN RETURN false; END IF;
            END IF;
            IF e ? 'offer_hold_hours' OR e->>'when_full' = 'waitlist' THEN
                IF jsonb_typeof(e->'offer_hold_hours') IS DISTINCT FROM 'number'
                   OR e->>'offer_hold_hours' !~ '^[1-9][0-9]{0,3}$' THEN RETURN false; END IF;
            END IF;
        END IF;
    END LOOP;
    RETURN true;
END;
$f$ LANGUAGE plpgsql STABLE;

-- Meters change only while the version is a draft, except that Stripe's ids
-- are filled in once, from NULL. FOR SHARE, so a concurrent publish waits for
-- this change, or this one sees it.
CREATE FUNCTION registry.offer_version_meters_guard() RETURNS trigger AS $t$
DECLARE
    old_version uuid;
    new_version uuid;
    v record;
BEGIN
    IF TG_OP = 'UPDATE'
       AND (to_jsonb(NEW) - ARRAY['stripe_meter_id', 'stripe_price_id'])
           = (to_jsonb(OLD) - ARRAY['stripe_meter_id', 'stripe_price_id'])
       AND (OLD.stripe_meter_id IS NULL OR NEW.stripe_meter_id IS NOT DISTINCT FROM OLD.stripe_meter_id)
       AND (OLD.stripe_price_id IS NULL OR NEW.stripe_price_id IS NOT DISTINCT FROM OLD.stripe_price_id)
    THEN
        RETURN NEW;
    END IF;
    IF TG_OP <> 'INSERT' THEN old_version := OLD.offer_version_id; END IF;
    IF TG_OP <> 'DELETE' THEN new_version := NEW.offer_version_id; END IF;
    FOR v IN EXECUTE format(
        'SELECT offer_id, version, published_at FROM %I.offer_versions WHERE id IN ($1, $2) FOR SHARE',
        TG_TABLE_SCHEMA) USING old_version, new_version
    LOOP
        IF v.published_at IS NOT NULL THEN
            RAISE EXCEPTION
                'offer % version % is published: its meters cannot be added, changed or removed. '
                'Publish a new version instead.', v.offer_id, v.version;
        END IF;
    END LOOP;
    RETURN CASE TG_OP WHEN 'DELETE' THEN OLD ELSE NEW END;
END;
$t$ LANGUAGE plpgsql;

-- TRUNCATE fires no row trigger, so it would empty a published version's
-- meters unseen.
CREATE FUNCTION registry.offer_version_meters_no_truncate() RETURNS trigger AS $t$
DECLARE
    published boolean;
BEGIN
    EXECUTE format(
        'SELECT EXISTS (SELECT 1 FROM %1$I.offer_version_meters m
                          JOIN %1$I.offer_versions v ON v.id = m.offer_version_id
                         WHERE v.published_at IS NOT NULL)', TG_TABLE_SCHEMA) INTO published;
    IF published THEN
        RAISE EXCEPTION 'offer_version_meters holds the meters of a published offer version: '
                        'it cannot be truncated. Publish a new version instead.';
    END IF;
    RETURN NULL;
END;
$t$ LANGUAGE plpgsql;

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

        EXECUTE format($f$
            CREATE TABLE %1$I.offer_version_meters (
                offer_version_id uuid NOT NULL
                    REFERENCES %1$I.offer_versions (id) ON DELETE CASCADE,
                meter_key text NOT NULL
                    CHECK (meter_key IN ('email_sends', 'workflow_runs', 'tenant_signups')),
                labels jsonb NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(labels) = 'object'),
                unit_price_cents integer NOT NULL CHECK (unit_price_cents >= 0),
                currency text NOT NULL CHECK (currency ~ '^[a-z]{3}$'),
                stripe_meter_id text,
                stripe_price_id text,
                PRIMARY KEY (offer_version_id, meter_key)
            )
        $f$, s);
        EXECUTE format($f$
            CREATE TRIGGER offer_version_meters_guard
                BEFORE INSERT OR UPDATE OR DELETE ON %I.offer_version_meters
                FOR EACH ROW EXECUTE FUNCTION registry.offer_version_meters_guard()
        $f$, s);
        EXECUTE format($f$
            CREATE TRIGGER offer_version_meters_no_truncate
                BEFORE TRUNCATE ON %I.offer_version_meters
                FOR EACH STATEMENT EXECUTE FUNCTION registry.offer_version_meters_no_truncate()
        $f$, s);
        EXECUTE format($f$
            ALTER TABLE %I.offer_versions ADD CONSTRAINT offer_versions_allowances_shape
                CHECK (NOT policies ? 'allowances' OR registry.metering_limits_ok(policies->'allowances', 'holder'))
        $f$, s);
        EXECUTE format($f$
            ALTER TABLE %I.resources
                ADD COLUMN limits jsonb NOT NULL DEFAULT '[]',
                ADD CONSTRAINT resources_limits_shape CHECK (registry.metering_limits_ok(limits, 'everyone'))
        $f$, s);
    END LOOP;
END $$;

COMMIT;
