-- ABOUTME: Publishes Solo v5: v4's price, plans and policies, plus email sending and a 200 bulk-email allowance a verified domain lifts.
-- ABOUTME: Its meters are email_sends and workflow_runs at 0 usd; each active v4 holder moves onto it; the daily mail cap setting goes.

-- Deploy registry:solo-v5-metering to pg
-- requires: offer-version-meters
-- (logically it needs retire-old-workflows, which publishes Solo v4)
--
-- The guard below is relaxed from retire-old-workflows' (v5 may add allowances
-- to v4's policies) because of perigrin's ruling, 2026-12-05: production holds
-- no studio tenants, so no holder agrees to anything it has not already seen.

BEGIN;

SET client_min_messages = 'warning';

DO $$
DECLARE
    paid text;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM registry.offer_versions
                    WHERE id = md5('retire-old-workflows/version')::uuid
                      AND published_at IS NOT NULL AND superseded_at IS NULL) THEN
        RAISE EXCEPTION 'cannot supersede Solo v4: it is not Solo''s current version';
    END IF;
    -- The payment link is set only at insert, so a moved holder would lose it.
    SELECT string_agg(DISTINCT coalesce(t.slug, coalesce(e.holder_user_id, e.holder_family_member_id)::text), ', ')
      INTO paid
      FROM registry.entitlements e LEFT JOIN registry.tenants t ON t.id = e.holder_tenant_id
     WHERE e.offer_version_id = md5('retire-old-workflows/version')::uuid
       AND e.state = 'active' AND e.payment_id IS NOT NULL;
    IF paid IS NOT NULL THEN
        RAISE EXCEPTION 'cannot move Solo v4 holders [%] to v5: their entitlements link a payment', paid;
    END IF;
END $$;

-- v5 as a draft on v4's terms, plus the allowance.
INSERT INTO registry.offer_versions
    (id, offer_id, version, resource_id, price_cents, currency, units_per_acceptance, per_booking_cap,
     policies, conditions, class_project_id)
SELECT md5('solo-v5-metering/version')::uuid, v.offer_id,
       (SELECT max(version) + 1 FROM registry.offer_versions WHERE offer_id = v.offer_id), v.resource_id,
       v.price_cents, v.currency, v.units_per_acceptance, v.per_booking_cap,
       v.policies || '{"allowances": [{"resource": "email sending", "labels": {"bulk": true}, "units": 200,
                                       "lifted_by": [{"kind": "holder_has_verified_domain"}]}]}'::jsonb,
       v.conditions, v.class_project_id
  FROM registry.offer_versions v WHERE v.id = md5('retire-old-workflows/version')::uuid;

INSERT INTO registry.offer_version_payment_plans (offer_version_id, id, kind, fraction)
SELECT md5('solo-v5-metering/version')::uuid, id, kind, fraction
  FROM registry.offer_version_payment_plans
 WHERE offer_version_id = md5('retire-old-workflows/version')::uuid;

-- v4's set plus email sending, which the allowance names.
INSERT INTO registry.offer_version_resources (offer_version_id, resource_id)
SELECT md5('solo-v5-metering/version')::uuid, resource_id
  FROM registry.offer_version_resources
 WHERE offer_version_id = md5('retire-old-workflows/version')::uuid
UNION
SELECT md5('solo-v5-metering/version')::uuid, '00000000-0000-0000-0001-000000000002'::uuid;

-- Free today: the meters record uses at no price.
INSERT INTO registry.offer_version_meters (offer_version_id, meter_key, unit_price_cents, currency)
SELECT md5('solo-v5-metering/version')::uuid, k, 0, 'usd'
  FROM unnest(ARRAY['email_sends', 'workflow_runs']) k;

-- Holders move without agreeing again, so only onto terms they already agreed to.
DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM registry.offer_versions v4, registry.offer_versions v5
         WHERE v4.id = md5('retire-old-workflows/version')::uuid
           AND v5.id = md5('solo-v5-metering/version')::uuid
           AND (v4.price_cents, v4.currency, v4.policies)
               IS DISTINCT FROM (v5.price_cents, v5.currency, v5.policies - 'allowances'))
    OR EXISTS (
        (SELECT id, kind, fraction FROM registry.offer_version_payment_plans
          WHERE offer_version_id = md5('retire-old-workflows/version')::uuid
         EXCEPT
         SELECT id, kind, fraction FROM registry.offer_version_payment_plans
          WHERE offer_version_id = md5('solo-v5-metering/version')::uuid)
        UNION ALL
        (SELECT id, kind, fraction FROM registry.offer_version_payment_plans
          WHERE offer_version_id = md5('solo-v5-metering/version')::uuid
         EXCEPT
         SELECT id, kind, fraction FROM registry.offer_version_payment_plans
          WHERE offer_version_id = md5('retire-old-workflows/version')::uuid))
    THEN
        RAISE EXCEPTION 'Solo v5 must keep v4''s price, fee and policies (it adds allowances only)';
    END IF;
    IF EXISTS (SELECT 1 FROM registry.offer_version_meters
                WHERE offer_version_id = md5('solo-v5-metering/version')::uuid AND unit_price_cents <> 0) THEN
        RAISE EXCEPTION 'Solo v5 meters must be free: holders move without agreeing to a price';
    END IF;
END $$;

-- One current version per offer: v4 steps down before v5 is published.
UPDATE registry.offer_versions SET superseded_at = now() WHERE id = md5('retire-old-workflows/version')::uuid;
UPDATE registry.offer_versions SET published_at = now() WHERE id = md5('solo-v5-metering/version')::uuid;

-- Each active v4 holder: v4 ends now and v5 begins at that instant on the same
-- plan and payer, under the terms version /terms now states (one not yet begun keeps its own start and end).
CREATE TEMPORARY TABLE solo_v4_holders ON COMMIT DROP AS
SELECT id, holder_tenant_id, holder_user_id, holder_family_member_id, payer_user_id, payment_plan_id,
       tstzrange(greatest(lower(in_effect), now()), upper(in_effect), '[)') AS v5_in_effect
  FROM registry.entitlements
 WHERE offer_version_id = md5('retire-old-workflows/version')::uuid AND state = 'active'
   AND (upper_inf(in_effect) OR upper(in_effect) > now());

UPDATE registry.entitlements e
   SET state = 'expired', ended_reason = 'superseded by Solo v5', ended_at = now(),
       in_effect = e.in_effect * tstzrange(NULL, now())
  FROM solo_v4_holders h WHERE e.id = h.id;

INSERT INTO registry.entitlements
    (holder_tenant_id, holder_user_id, holder_family_member_id, payer_user_id, offer_version_id, payment_plan_id,
     in_effect, terms_version)
SELECT holder_tenant_id, holder_user_id, holder_family_member_id, payer_user_id,
       md5('solo-v5-metering/version')::uuid, payment_plan_id, v5_in_effect, '2026-12-05'
  FROM solo_v4_holders;

-- The allowance replaces the send-time cap.
DELETE FROM registry.platform_settings WHERE key = 'unverified_tenant_daily_mail_cap';

COMMIT;
