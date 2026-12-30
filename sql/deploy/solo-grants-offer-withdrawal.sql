-- ABOUTME: Publishes Solo v8: v7's terms and set, with the run right to the workflow by which an admin takes back an offer.
-- ABOUTME: Moves each active v7 holder onto it, on the same plan and the same version of the terms.

-- Deploy registry:solo-grants-offer-withdrawal to pg
-- requires: offers-removed-at
-- (logically it needs solo-grants-page-editor, which publishes Solo v7)

BEGIN;

SET client_min_messages = 'warning';

-- The release still serving takes signups meanwhile. One that is still open has accepted v7, and nothing below would
-- see its tenant. This waits for it, and holds the next until all is in place.
LOCK TABLE registry.tenants IN SHARE ROW EXCLUSIVE MODE;

DO $$
DECLARE
    paid text;
BEGIN
    -- FOR UPDATE waits for whoever is accepting v7 now, who then is a holder to move.
    -- v8 is there already when this committed before and sqitch could not record it.
    PERFORM 1 FROM registry.offer_versions
      WHERE id IN (md5('solo-grants-page-editor/version')::uuid, md5('solo-grants-offer-withdrawal/version')::uuid)
        AND published_at IS NOT NULL AND superseded_at IS NULL
        FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'cannot supersede Solo v7: it is not Solo''s current version';
    END IF;
    -- The payment link is set only at insert, so a moved holder would lose it.
    SELECT string_agg(DISTINCT coalesce(t.slug, coalesce(e.holder_user_id, e.holder_family_member_id)::text), ', ')
      INTO paid
      FROM registry.entitlements e LEFT JOIN registry.tenants t ON t.id = e.holder_tenant_id
     WHERE e.offer_version_id = md5('solo-grants-page-editor/version')::uuid
       AND e.state = 'active' AND e.payment_id IS NOT NULL;
    IF paid IS NOT NULL THEN
        RAISE EXCEPTION 'cannot move Solo v7 holders [%] to v8: their entitlements link a payment', paid;
    END IF;
END $$;

-- With v8 there, only the holders are left to move and the checks to ask.
SELECT NOT EXISTS (SELECT 1 FROM registry.offer_versions
                    WHERE id = md5('solo-grants-offer-withdrawal/version')::uuid) AS is_v8_to_make \gset
\if :is_v8_to_make

-- The workflow is imported after the migrations, so its right is made here, with an id by which the revert knows it.
INSERT INTO registry.resources (id, name, kind)
SELECT md5('solo-grants-offer-withdrawal/resource')::uuid, 'run:offer-withdrawal', 'unbounded'
 WHERE NOT EXISTS (SELECT 1 FROM registry.resources WHERE name = 'run:offer-withdrawal');

-- v8 as a draft on v7's terms, all of them, because its holders move without agreeing again.
INSERT INTO registry.offer_versions
    (id, offer_id, version, resource_id, price_cents, currency, units_per_acceptance, per_booking_cap,
     policies, conditions, class_project_id)
SELECT md5('solo-grants-offer-withdrawal/version')::uuid, v.offer_id,
       (SELECT max(version) + 1 FROM registry.offer_versions WHERE offer_id = v.offer_id), v.resource_id,
       v.price_cents, v.currency, v.units_per_acceptance, v.per_booking_cap, v.policies, v.conditions,
       v.class_project_id
  FROM registry.offer_versions v WHERE v.id = md5('solo-grants-page-editor/version')::uuid;

INSERT INTO registry.offer_version_payment_plans
    (offer_version_id, id, kind, fraction, count, cadence, surcharge_pct)
SELECT md5('solo-grants-offer-withdrawal/version')::uuid, id, kind, fraction, count, cadence, surcharge_pct
  FROM registry.offer_version_payment_plans
 WHERE offer_version_id = md5('solo-grants-page-editor/version')::uuid;

-- Without Stripe's ids, which the meter billing job makes for each version.
INSERT INTO registry.offer_version_meters (offer_version_id, meter_key, labels, unit_price_cents, currency)
SELECT md5('solo-grants-offer-withdrawal/version')::uuid, meter_key, labels, unit_price_cents, currency
  FROM registry.offer_version_meters
 WHERE offer_version_id = md5('solo-grants-page-editor/version')::uuid;

INSERT INTO registry.offer_version_resources (offer_version_id, resource_id)
SELECT md5('solo-grants-offer-withdrawal/version')::uuid, r.id
  FROM registry.resources r
 WHERE r.name = 'run:offer-withdrawal'
    OR r.id IN (SELECT resource_id FROM registry.offer_version_resources
                 WHERE offer_version_id = md5('solo-grants-page-editor/version')::uuid);

-- One current version per offer: v7 steps down before v8 is published.
UPDATE registry.offer_versions SET superseded_at = now() WHERE id = md5('solo-grants-page-editor/version')::uuid;
UPDATE registry.offer_versions SET published_at = now() WHERE id = md5('solo-grants-offer-withdrawal/version')::uuid;

\endif

-- Each active v7 holder: v7 ends now and v8 begins at that instant on the same
-- plan, payer and terms version (one not yet begun keeps its own start and end).
-- Their copies of the workflow come with the sweep after the deploy (reconcile_granted_workflows).
CREATE TEMPORARY TABLE solo_v7_holders ON COMMIT DROP AS
SELECT id, holder_tenant_id, holder_user_id, holder_family_member_id, payer_user_id, payment_plan_id,
       terms_version, tstzrange(greatest(lower(in_effect), now()), upper(in_effect), '[)') AS v8_in_effect
  FROM registry.entitlements
 WHERE offer_version_id = md5('solo-grants-page-editor/version')::uuid AND state = 'active'
   AND (upper_inf(in_effect) OR upper(in_effect) > now());

-- The reason keeps when a limited term was to end, which is cut off the term here.
UPDATE registry.entitlements e
   SET state = 'expired', ended_at = now(),
       ended_reason = 'superseded by Solo v8' || coalesce(', was to end ' || upper(e.in_effect), ''),
       in_effect = e.in_effect * tstzrange(NULL, now())
  FROM solo_v7_holders h WHERE e.id = h.id;

INSERT INTO registry.entitlements
    (holder_tenant_id, holder_user_id, holder_family_member_id, payer_user_id, offer_version_id, payment_plan_id,
     in_effect, terms_version)
SELECT holder_tenant_id, holder_user_id, holder_family_member_id, payer_user_id,
       md5('solo-grants-offer-withdrawal/version')::uuid, payment_plan_id, v8_in_effect, terms_version
  FROM solo_v7_holders;

-- What verify asks, asked before anything is kept. The revert refuses once somebody holds v8, so a verify that failed
-- would leave a v8 of which sqitch knows nothing, and every later deploy would stop. This rolls all of it back.
DO $$
DECLARE
    v7      constant uuid := md5('solo-grants-page-editor/version');
    v8      constant uuid := md5('solo-grants-offer-withdrawal/version');
    differs text;
    holders text;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM registry.offer_versions WHERE id = v8 AND published_at IS NOT NULL)
    OR NOT EXISTS (SELECT 1 FROM registry.offer_versions WHERE id = v7 AND superseded_at IS NOT NULL)
    THEN
        RAISE EXCEPTION 'solo-grants-offer-withdrawal: Solo v8 is not published, or Solo v7 is not superseded';
    END IF;

    -- What each version is, a row for each thing. Those of only one of the two are the difference.
    WITH parts AS (
        SELECT id AS version, 'terms' AS part,
               to_jsonb(v) - ARRAY['id', 'version', 'published_at', 'superseded_at', 'created_at'] AS what
          FROM registry.offer_versions v
        UNION ALL
        SELECT offer_version_id, 'payment plan', to_jsonb(p) - 'offer_version_id'
          FROM registry.offer_version_payment_plans p
        UNION ALL
        SELECT offer_version_id, 'meter', to_jsonb(m) - ARRAY['offer_version_id', 'stripe_meter_id', 'stripe_price_id']
          FROM registry.offer_version_meters m
        UNION ALL
        SELECT s.offer_version_id, 'right', to_jsonb(r.name)
          FROM registry.offer_version_resources s JOIN registry.resources r ON r.id = s.resource_id
    ), expected AS (
        SELECT part, what FROM parts WHERE version = v7
        UNION ALL
        SELECT 'right', '"run:offer-withdrawal"'
    ), actual AS (
        SELECT part, what FROM parts WHERE version = v8
    )
    SELECT string_agg(d.part || ' ' || d.what, '; ') INTO differs
      FROM ((TABLE expected EXCEPT TABLE actual) UNION ALL (TABLE actual EXCEPT TABLE expected)) d;
    IF differs IS NOT NULL THEN
        RAISE EXCEPTION 'solo-grants-offer-withdrawal: Solo v8 differs from v7 by more than run:offer-withdrawal, or lacks that: %', differs;
    END IF;

    -- One whose time is over was not moved.
    SELECT string_agg(DISTINCT coalesce(t.slug, coalesce(e.holder_user_id, e.holder_family_member_id)::text), ', ')
      INTO holders
      FROM registry.entitlements e LEFT JOIN registry.tenants t ON t.id = e.holder_tenant_id
     WHERE e.offer_version_id = v7 AND e.state = 'active'
       AND (upper_inf(e.in_effect) OR upper(e.in_effect) > now());
    IF holders IS NOT NULL THEN
        RAISE EXCEPTION 'solo-grants-offer-withdrawal: [%] still hold Solo v7', holders;
    END IF;

    -- v8 may have ended since, and is empty if that was before it began. One of v7 that had not begun is empty too.
    -- When a term was to end is in the reason, because the move cut the term itself.
    SELECT string_agg(DISTINCT coalesce(t.slug, coalesce(o.holder_user_id, o.holder_family_member_id)::text), ', ')
      INTO holders
      FROM registry.entitlements o LEFT JOIN registry.tenants t ON t.id = o.holder_tenant_id
     WHERE o.offer_version_id = v7 AND o.ended_reason LIKE 'superseded by Solo v8%'
       AND NOT EXISTS (
           SELECT 1 FROM registry.entitlements n
            WHERE n.offer_version_id = v8
              AND (n.holder_tenant_id, n.holder_user_id, n.holder_family_member_id, n.payer_user_id, n.payment_plan_id, n.terms_version)
                  IS NOT DISTINCT FROM
                  (o.holder_tenant_id, o.holder_user_id, o.holder_family_member_id, o.payer_user_id, o.payment_plan_id, o.terms_version)
              AND (isempty(n.in_effect) OR lower(n.in_effect) = o.ended_at
                   OR isempty(o.in_effect) AND lower(n.in_effect) > o.ended_at)
              AND (n.state <> 'active' OR upper(n.in_effect) IS NOT DISTINCT FROM
                   substring(o.ended_reason FROM 'was to end (.+)$')::timestamptz));
    IF holders IS NOT NULL THEN
        RAISE EXCEPTION 'solo-grants-offer-withdrawal: [%] did not keep their plan, terms and end when they moved to Solo v8', holders;
    END IF;
END $$;

COMMIT;
