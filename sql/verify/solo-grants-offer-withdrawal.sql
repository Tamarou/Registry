-- ABOUTME: Verify Solo v8 is published (a later Solo version may supersede it), and is v7 but for the right to take back an offer.
-- ABOUTME: Also fails while anyone still holds v7 in effect, or when one who was moved is not on the same plan and terms from that instant until the same end.

-- Verify registry:solo-grants-offer-withdrawal on pg

BEGIN;

-- The deploy asks the same before it commits; t/database/solo-grants-offer-withdrawal.t holds the two alike.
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

ROLLBACK;
