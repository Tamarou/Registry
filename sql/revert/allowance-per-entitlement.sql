-- ABOUTME: Reverts allowance-per-entitlement: metering_limits_ok again refuses an allowance that names per.
-- ABOUTME: Refuses while a version still says per, since its allowance would then be counted per holder unseen.

-- Revert registry:allowance-per-entitlement from pg

BEGIN;

DO $$
DECLARE
    s name;
    n bigint;
BEGIN
    FOR s IN SELECT 'registry'::name UNION ALL SELECT slug::name FROM registry.tenants WHERE slug != 'registry' LOOP
        CONTINUE WHEN to_regclass(format('%I.offer_versions', s)) IS NULL;
        EXECUTE format($q$SELECT count(*) FROM %I.offer_versions v, jsonb_array_elements(coalesce(v.policies->'allowances', '[]')) a
                         WHERE a ? 'per'$q$, s) INTO n;
        IF n > 0 THEN
            RAISE EXCEPTION 'allowance-per-entitlement: %.offer_versions has % allowance(s) naming per; supersede them first', s, n;
        END IF;
    END LOOP;
END $$;

CREATE OR REPLACE FUNCTION registry.metering_limits_ok(entries jsonb, scope text) RETURNS boolean AS $f$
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

-- Tenants hold copies of registry's functions: re-copy the one this change replaced.
DO $$ BEGIN PERFORM registry.sync_tenant_code(); END $$;

COMMIT;
