-- ABOUTME: Every offer a schema makes to itself says its rights never expire, which is how they have always behaved.
-- ABOUTME: Stamps the published versions that said nothing, and the function that writes registry's run right at import.

-- Deploy registry:self-offers-never-expire to pg
-- requires: tenant-message-reach

BEGIN;

SET client_min_messages = 'warning';

-- An offer version with no expiry policy is one the expire_entitlements sweep
-- cannot read, so it reports it as an error on every run (#577). The platform's
-- $0 offers to itself were all written that way, and so was the run right to a
-- workflow a tenant writes.
--
-- A published version is immutable, and this changes one, once, in place: the
-- missing key only, and to the value the sweep already treats it as. No holder's
-- terms change, since the holder of such an offer is its offerer. New versions
-- would mean ending and regranting every right the platform runs on. Any other
-- published version without an expiry is left alone, for the sweep to report.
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
        EXECUTE format('ALTER TABLE %I.offer_versions DISABLE TRIGGER offer_versions_immutable', s);
        EXECUTE format($f$
            UPDATE %I.offer_versions
               SET policies = policies || '{"expiry": {"kind": "never"}}'
             WHERE published_at IS NOT NULL
               AND conditions @> '[{"kind": "holder_is_offerer"}]'
               AND coalesce(policies->'expiry'->>'kind', '') = ''
        $f$, s);
        EXECUTE format('ALTER TABLE %I.offer_versions ENABLE TRIGGER offer_versions_immutable', s);
    END LOOP;
END $$;

-- As registry-run-right-at-import left it, with the expiry stated.
CREATE OR REPLACE FUNCTION registry.registry_holds_run_right(wf_slug text) RETURNS void AS $f$
DECLARE
    run_resource uuid;
    run_offer    uuid := md5('workflow-run-entitlements/offer/' || wf_slug)::uuid;
    run_version  uuid := md5('workflow-run-entitlements/version/' || wf_slug)::uuid;
BEGIN
    IF (SELECT count(*) FROM registry.resources WHERE name = 'run:' || wf_slug) > 1 THEN
        RAISE EXCEPTION 'cannot record the run right to %: more than one run:% resource', wf_slug, wf_slug;
    END IF;
    SELECT id INTO run_resource FROM registry.resources WHERE name = 'run:' || wf_slug;

    IF run_resource IS NOT NULL AND EXISTS (
        SELECT 1 FROM registry.entitlements e
          JOIN registry.offer_versions v ON v.id = e.offer_version_id
         WHERE e.holder_tenant_id = '00000000-0000-0000-0000-000000000000'
           AND e.state = 'active' AND e.in_effect @> now()
           AND (v.resource_id = run_resource OR run_resource IN
                (SELECT s.resource_id FROM registry.offer_version_resources s WHERE s.offer_version_id = v.id)))
    THEN
        RETURN;
    END IF;

    IF run_resource IS NULL THEN
        run_resource := md5('workflow-run-entitlements/resource/' || wf_slug)::uuid;
        INSERT INTO registry.resources (id, name, kind) VALUES (run_resource, 'run:' || wf_slug, 'unbounded');
    END IF;
    INSERT INTO registry.offers (id, name) VALUES (run_offer, 'Platform run ' || wf_slug)
        ON CONFLICT (id) DO NOTHING;
    -- A published version's plans are immutable, so its rows are written once.
    IF NOT EXISTS (SELECT 1 FROM registry.offer_versions WHERE id = run_version) THEN
        INSERT INTO registry.offer_versions
            (id, offer_id, version, resource_id, price_cents, units_per_acceptance, per_booking_cap,
             policies, conditions)
        VALUES (run_version, run_offer, 1, run_resource, 0, 1, 1,
                '{"refund": {"kind": "none"}, "expiry": {"kind": "never"}}', '[{"kind": "holder_is_offerer"}]');
        INSERT INTO registry.offer_version_payment_plans (offer_version_id, id, kind)
        VALUES (run_version, 'one_time', 'one_time');
        UPDATE registry.offer_versions SET published_at = now() WHERE id = run_version;
    END IF;
    INSERT INTO registry.entitlements (id, holder_tenant_id, offer_version_id, payment_plan_id, in_effect)
    VALUES (md5('workflow-run-entitlements/entitlement/' || wf_slug)::uuid,
            '00000000-0000-0000-0000-000000000000', run_version, 'one_time', tstzrange(now(), NULL, '[)'))
        ON CONFLICT (id) DO NOTHING;
END;
$f$ LANGUAGE plpgsql;

-- Tenants hold copies of registry's functions: re-copy the one this change replaced.
DO $$ BEGIN PERFORM registry.sync_tenant_code(); END $$;

COMMIT;
