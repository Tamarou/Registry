-- ABOUTME: Deletes the old camp, pricing-plan, session and drop/transfer workflows, their steps and runs, in registry and every tenant schema.
-- ABOUTME: Publishes Solo v4: v3's price, fee, policies and set less those workflows' run rights; each active v3 holder moves onto it.

-- Deploy registry:retire-old-workflows to pg
-- requires: entitlement-expired-can-be-refunded
-- (logically it needs solo-grants-session-workflows, which publishes Solo v3)

BEGIN;

SET client_min_messages = 'warning';

-- The old path is replaced by session-setup, session-checkout and the
-- entitlement workflows, and must not run beside them. Stored rows go here;
-- `registry workflow import` has no YAML left to rebuild them from.
-- perigrin, 2026-11-27 (plan contradiction A): a stamped entitlement never
-- changes, so v3 holders keep the retired run rights unless they move. They
-- move to v4, which differs from v3 only by lacking those rights.
CREATE TEMPORARY TABLE retired_workflows (slug text PRIMARY KEY) ON COMMIT DROP;
INSERT INTO retired_workflows (slug) VALUES
    ('admin-drop-approval'),
    ('admin-transfer-approval'),
    ('drop-request-processing'),
    ('parent-drop-request'),
    ('parent-transfer-request'),
    ('pricing-plan-creation'),
    ('session-creation'),
    ('summer-camp-registration'),
    ('transfer-request-processing');

DO $$
DECLARE
    paid text;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM registry.offer_versions
                    WHERE id = md5('solo-grants-session-workflows/version')::uuid
                      AND published_at IS NOT NULL AND superseded_at IS NULL) THEN
        RAISE EXCEPTION 'cannot supersede Solo v3: it is not Solo''s current version';
    END IF;
    -- The payment link is set only at insert, so a moved holder would lose it.
    SELECT string_agg(DISTINCT coalesce(t.slug, coalesce(e.holder_user_id, e.holder_family_member_id)::text), ', ')
      INTO paid
      FROM registry.entitlements e LEFT JOIN registry.tenants t ON t.id = e.holder_tenant_id
     WHERE e.offer_version_id = md5('solo-grants-session-workflows/version')::uuid
       AND e.state = 'active' AND e.payment_id IS NOT NULL;
    IF paid IS NOT NULL THEN
        RAISE EXCEPTION 'cannot move Solo v3 holders [%] to v4: their entitlements link a payment', paid;
    END IF;
END $$;

-- The stored workflows, in registry and every tenant: runs, then steps, then the workflow;
-- then the templates and outcome definitions only they used (as Tenant::_drop_workflow_copy does).
DO $$
DECLARE
    s name;
    tpls uuid[];
    ods uuid[];
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.workflows', s)) IS NULL;

        -- A run that continues a retired one has nothing left to continue.
        EXECUTE format($f$
            UPDATE %1$I.workflow_runs SET continuation_id = NULL
             WHERE continuation_id IN (SELECT r.id FROM %1$I.workflow_runs r
                                         JOIN %1$I.workflows w ON w.id = r.workflow_id
                                         JOIN retired_workflows d ON d.slug = w.slug)
        $f$, s);
        EXECUTE format($f$
            DELETE FROM %1$I.workflow_runs
             WHERE workflow_id IN (SELECT w.id FROM %1$I.workflows w JOIN retired_workflows d ON d.slug = w.slug)
        $f$, s);
        -- Rows the retired steps use, and templates named for a retired workflow.
        EXECUTE format($f$
            SELECT coalesce(array_agg(DISTINCT id), '{}') FROM (
                SELECT st.template_id AS id FROM %1$I.workflow_steps st
                  JOIN %1$I.workflows w ON w.id = st.workflow_id JOIN retired_workflows d ON d.slug = w.slug
                UNION
                SELECT t.id FROM %1$I.templates t JOIN retired_workflows d ON t.name LIKE d.slug || '/%%') x
             WHERE id IS NOT NULL
        $f$, s) INTO tpls;
        EXECUTE format($f$
            SELECT coalesce(array_agg(DISTINCT st.outcome_definition_id), '{}') FROM %1$I.workflow_steps st
              JOIN %1$I.workflows w ON w.id = st.workflow_id JOIN retired_workflows d ON d.slug = w.slug
             WHERE st.outcome_definition_id IS NOT NULL
        $f$, s) INTO ods;
        EXECUTE format($f$
            DELETE FROM %1$I.workflow_steps
             WHERE workflow_id IN (SELECT w.id FROM %1$I.workflows w JOIN retired_workflows d ON d.slug = w.slug)
        $f$, s);
        EXECUTE format($f$
            DELETE FROM %1$I.workflows WHERE slug IN (SELECT slug FROM retired_workflows)
        $f$, s);
        EXECUTE format($f$
            DELETE FROM %1$I.templates t WHERE t.id = ANY($1)
               AND NOT EXISTS (SELECT 1 FROM %1$I.workflow_steps st WHERE st.template_id = t.id)
        $f$, s) USING tpls;
        EXECUTE format($f$
            DELETE FROM %1$I.outcome_definitions o WHERE o.id = ANY($1)
               AND NOT EXISTS (SELECT 1 FROM %1$I.workflow_steps st WHERE st.outcome_definition_id = o.id)
        $f$, s) USING ods;
    END LOOP;
END $$;

-- v4 as a draft on v3's terms.
INSERT INTO registry.offer_versions
    (id, offer_id, version, resource_id, price_cents, currency, units_per_acceptance, per_booking_cap,
     policies, conditions, class_project_id)
SELECT md5('retire-old-workflows/version')::uuid, v.offer_id,
       (SELECT max(version) + 1 FROM registry.offer_versions WHERE offer_id = v.offer_id), v.resource_id,
       v.price_cents, v.currency, v.units_per_acceptance, v.per_booking_cap, v.policies, v.conditions,
       v.class_project_id
  FROM registry.offer_versions v WHERE v.id = md5('solo-grants-session-workflows/version')::uuid;

INSERT INTO registry.offer_version_payment_plans (offer_version_id, id, kind, fraction)
SELECT md5('retire-old-workflows/version')::uuid, id, kind, fraction
  FROM registry.offer_version_payment_plans
 WHERE offer_version_id = md5('solo-grants-session-workflows/version')::uuid;

-- v3's set less the retired workflows' run rights (the resources stay: v1 to v3 list them).
INSERT INTO registry.offer_version_resources (offer_version_id, resource_id)
SELECT md5('retire-old-workflows/version')::uuid, s.resource_id
  FROM registry.offer_version_resources s JOIN registry.resources r ON r.id = s.resource_id
 WHERE s.offer_version_id = md5('solo-grants-session-workflows/version')::uuid
   AND r.name NOT IN (SELECT 'run:' || slug FROM retired_workflows);

-- Holders move without agreeing again, so only onto terms they already agreed to.
DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM registry.offer_versions v3, registry.offer_versions v4
         WHERE v3.id = md5('solo-grants-session-workflows/version')::uuid
           AND v4.id = md5('retire-old-workflows/version')::uuid
           AND (v3.price_cents, v3.currency, v3.policies) IS DISTINCT FROM (v4.price_cents, v4.currency, v4.policies))
    OR EXISTS (
        (SELECT id, kind, fraction FROM registry.offer_version_payment_plans
          WHERE offer_version_id = md5('solo-grants-session-workflows/version')::uuid
         EXCEPT
         SELECT id, kind, fraction FROM registry.offer_version_payment_plans
          WHERE offer_version_id = md5('retire-old-workflows/version')::uuid)
        UNION ALL
        (SELECT id, kind, fraction FROM registry.offer_version_payment_plans
          WHERE offer_version_id = md5('retire-old-workflows/version')::uuid
         EXCEPT
         SELECT id, kind, fraction FROM registry.offer_version_payment_plans
          WHERE offer_version_id = md5('solo-grants-session-workflows/version')::uuid))
    THEN
        RAISE EXCEPTION 'Solo v4 must keep v3''s price, fee and policies';
    END IF;
END $$;

-- One current version per offer: v3 steps down before v4 is published.
UPDATE registry.offer_versions SET superseded_at = now() WHERE id = md5('solo-grants-session-workflows/version')::uuid;
UPDATE registry.offer_versions SET published_at = now() WHERE id = md5('retire-old-workflows/version')::uuid;

-- Each active v3 holder: v3 ends now and v4 begins at that instant on the same
-- plan, payer and terms version (one not yet begun keeps its own start and end).
CREATE TEMPORARY TABLE solo_v3_holders ON COMMIT DROP AS
SELECT id, holder_tenant_id, holder_user_id, holder_family_member_id, payer_user_id, payment_plan_id,
       terms_version, tstzrange(greatest(lower(in_effect), now()), upper(in_effect), '[)') AS v4_in_effect
  FROM registry.entitlements
 WHERE offer_version_id = md5('solo-grants-session-workflows/version')::uuid AND state = 'active'
   AND (upper_inf(in_effect) OR upper(in_effect) > now());

UPDATE registry.entitlements e
   SET state = 'expired', ended_reason = 'superseded by Solo v4', ended_at = now(),
       in_effect = e.in_effect * tstzrange(NULL, now())
  FROM solo_v3_holders h WHERE e.id = h.id;

INSERT INTO registry.entitlements
    (holder_tenant_id, holder_user_id, holder_family_member_id, payer_user_id, offer_version_id, payment_plan_id,
     in_effect, terms_version)
SELECT holder_tenant_id, holder_user_id, holder_family_member_id, payer_user_id,
       md5('retire-old-workflows/version')::uuid, payment_plan_id, v4_in_effect, terms_version
  FROM solo_v3_holders;

COMMIT;
