-- ABOUTME: Deletes seven dead or superseded workflows (their steps, runs, templates) in registry and every tenant schema.
-- ABOUTME: Publishes Solo v6: v5's price, plans, policies and meters, set less those workflows' run rights; each active v5 holder moves onto it.

-- Deploy registry:retire-stale-workflows to pg
-- requires: drop-stale-admin-task-selection
-- (logically it needs solo-v5-metering, which publishes Solo v5)

BEGIN;

SET client_min_messages = 'warning';

-- program-creation-enhanced (a copy of program-creation), outcome-definition-creation,
-- __default__ and workflow-step-creation had no working page or no importer; event-creation,
-- project-creation and location-creation are superseded by program-creation, location-management
-- and session-setup (owner approved). Stored rows go here; `registry workflow import` has no YAML
-- left to rebuild them from. As retire-old-workflows did, Solo v6 differs from v5 only by lacking
-- those run rights, so a holder moves onto it without agreeing to anything new.
CREATE TEMPORARY TABLE retired_workflows (slug text PRIMARY KEY) ON COMMIT DROP;
INSERT INTO retired_workflows (slug) VALUES
    ('__default__'),
    ('event-creation'),
    ('location-creation'),
    ('outcome-definition-creation'),
    ('program-creation-enhanced'),
    ('project-creation'),
    ('workflow-step-creation');

DO $$
DECLARE
    paid text;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM registry.offer_versions
                    WHERE id = md5('solo-v5-metering/version')::uuid
                      AND published_at IS NOT NULL AND superseded_at IS NULL) THEN
        RAISE EXCEPTION 'cannot supersede Solo v5: it is not Solo''s current version';
    END IF;
    -- The payment link is set only at insert, so a moved holder would lose it.
    SELECT string_agg(DISTINCT coalesce(t.slug, coalesce(e.holder_user_id, e.holder_family_member_id)::text), ', ')
      INTO paid
      FROM registry.entitlements e LEFT JOIN registry.tenants t ON t.id = e.holder_tenant_id
     WHERE e.offer_version_id = md5('solo-v5-metering/version')::uuid
       AND e.state = 'active' AND e.payment_id IS NOT NULL;
    IF paid IS NOT NULL THEN
        RAISE EXCEPTION 'cannot move Solo v5 holders [%] to v6: their entitlements link a payment', paid;
    END IF;
END $$;

-- The workflow builder offered CreateEvent and CreateProject as step classes, so a workflow that is not
-- being retired may use a class this change's code deletes; it would fail at that step. Refuse, naming it.
DO $$
DECLARE
    s name;
    r record;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.workflows', s)) IS NULL;
        FOR r IN EXECUTE format($f$
            SELECT w.slug, st.class FROM %1$I.workflow_steps st JOIN %1$I.workflows w ON w.id = st.workflow_id
             WHERE st.class IN ('Registry::DAO::WorkflowSteps::CreateEvent', 'Registry::DAO::WorkflowSteps::CreateProject',
                                'Registry::DAO::WorkflowSteps::CreateLocation', 'Registry::DAO::WorkflowSteps::CreateLocationWithAddress')
               AND NOT (w.authored_by = 'registry' AND w.slug IN (SELECT slug FROM retired_workflows))
             LIMIT 1
        $f$, s)
        LOOP
            RAISE EXCEPTION 'cannot retire the step classes: workflow % in schema % uses % ', r.slug, s, r.class;
        END LOOP;
    END LOOP;
END $$;

-- The stored workflows, in registry and every tenant: runs, then steps, then the workflow;
-- then the templates and outcome definitions only they used (as retire-old-workflows did).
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

        EXECUTE format($f$
            UPDATE %1$I.workflow_runs SET continuation_id = NULL
             WHERE continuation_id IN (SELECT r.id FROM %1$I.workflow_runs r
                                         JOIN %1$I.workflows w ON w.id = r.workflow_id
                                         JOIN retired_workflows d ON d.slug = w.slug AND w.authored_by = 'registry')
        $f$, s);
        EXECUTE format($f$
            DELETE FROM %1$I.workflow_runs
             WHERE workflow_id IN (SELECT w.id FROM %1$I.workflows w JOIN retired_workflows d ON d.slug = w.slug AND w.authored_by = 'registry')
        $f$, s);
        EXECUTE format($f$
            SELECT coalesce(array_agg(DISTINCT id), '{}') FROM (
                SELECT st.template_id AS id FROM %1$I.workflow_steps st
                  JOIN %1$I.workflows w ON w.id = st.workflow_id JOIN retired_workflows d ON d.slug = w.slug AND w.authored_by = 'registry'
                UNION
                SELECT t.id FROM %1$I.templates t JOIN retired_workflows d ON starts_with(t.name, d.slug || '/')
                 AND NOT EXISTS (SELECT 1 FROM %1$I.workflows x WHERE x.slug = d.slug AND x.authored_by IS DISTINCT FROM 'registry')) x
             WHERE id IS NOT NULL
        $f$, s) INTO tpls;
        EXECUTE format($f$
            SELECT coalesce(array_agg(DISTINCT st.outcome_definition_id), '{}') FROM %1$I.workflow_steps st
              JOIN %1$I.workflows w ON w.id = st.workflow_id JOIN retired_workflows d ON d.slug = w.slug AND w.authored_by = 'registry'
             WHERE st.outcome_definition_id IS NOT NULL
        $f$, s) INTO ods;
        EXECUTE format($f$
            DELETE FROM %1$I.workflow_steps
             WHERE workflow_id IN (SELECT w.id FROM %1$I.workflows w JOIN retired_workflows d ON d.slug = w.slug AND w.authored_by = 'registry')
        $f$, s);
        EXECUTE format($f$
            DELETE FROM %1$I.workflows WHERE authored_by = 'registry' AND slug IN (SELECT slug FROM retired_workflows)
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

-- v6 as a draft on v5's terms.
INSERT INTO registry.offer_versions
    (id, offer_id, version, resource_id, price_cents, currency, units_per_acceptance, per_booking_cap,
     policies, conditions, class_project_id)
SELECT md5('retire-stale-workflows/version')::uuid, v.offer_id,
       (SELECT max(version) + 1 FROM registry.offer_versions WHERE offer_id = v.offer_id), v.resource_id,
       v.price_cents, v.currency, v.units_per_acceptance, v.per_booking_cap, v.policies, v.conditions,
       v.class_project_id
  FROM registry.offer_versions v WHERE v.id = md5('solo-v5-metering/version')::uuid;

INSERT INTO registry.offer_version_payment_plans (offer_version_id, id, kind, fraction)
SELECT md5('retire-stale-workflows/version')::uuid, id, kind, fraction
  FROM registry.offer_version_payment_plans
 WHERE offer_version_id = md5('solo-v5-metering/version')::uuid;

INSERT INTO registry.offer_version_meters (offer_version_id, meter_key, labels, unit_price_cents, currency)
SELECT md5('retire-stale-workflows/version')::uuid, meter_key, labels, unit_price_cents, currency
  FROM registry.offer_version_meters
 WHERE offer_version_id = md5('solo-v5-metering/version')::uuid;

-- v5's set less the retired workflows' run rights (the resources stay: v1 to v5 list them).
INSERT INTO registry.offer_version_resources (offer_version_id, resource_id)
SELECT md5('retire-stale-workflows/version')::uuid, s.resource_id
  FROM registry.offer_version_resources s JOIN registry.resources r ON r.id = s.resource_id
 WHERE s.offer_version_id = md5('solo-v5-metering/version')::uuid
   AND r.name NOT IN (SELECT 'run:' || slug FROM retired_workflows);

-- Holders move without agreeing again, so only onto terms they already agreed to.
DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM registry.offer_versions v5, registry.offer_versions v6
         WHERE v5.id = md5('solo-v5-metering/version')::uuid
           AND v6.id = md5('retire-stale-workflows/version')::uuid
           AND (v5.price_cents, v5.currency, v5.policies) IS DISTINCT FROM (v6.price_cents, v6.currency, v6.policies))
    OR EXISTS (
        (SELECT id, kind, fraction FROM registry.offer_version_payment_plans
          WHERE offer_version_id = md5('solo-v5-metering/version')::uuid
         EXCEPT
         SELECT id, kind, fraction FROM registry.offer_version_payment_plans
          WHERE offer_version_id = md5('retire-stale-workflows/version')::uuid)
        UNION ALL
        (SELECT id, kind, fraction FROM registry.offer_version_payment_plans
          WHERE offer_version_id = md5('retire-stale-workflows/version')::uuid
         EXCEPT
         SELECT id, kind, fraction FROM registry.offer_version_payment_plans
          WHERE offer_version_id = md5('solo-v5-metering/version')::uuid))
    OR EXISTS (
        (SELECT meter_key, labels, unit_price_cents, currency FROM registry.offer_version_meters
          WHERE offer_version_id = md5('solo-v5-metering/version')::uuid
         EXCEPT
         SELECT meter_key, labels, unit_price_cents, currency FROM registry.offer_version_meters
          WHERE offer_version_id = md5('retire-stale-workflows/version')::uuid)
        UNION ALL
        (SELECT meter_key, labels, unit_price_cents, currency FROM registry.offer_version_meters
          WHERE offer_version_id = md5('retire-stale-workflows/version')::uuid
         EXCEPT
         SELECT meter_key, labels, unit_price_cents, currency FROM registry.offer_version_meters
          WHERE offer_version_id = md5('solo-v5-metering/version')::uuid))
    THEN
        RAISE EXCEPTION 'Solo v6 must keep v5''s price, fee, policies and meters';
    END IF;
END $$;

-- One current version per offer: v5 steps down before v6 is published.
UPDATE registry.offer_versions SET superseded_at = now() WHERE id = md5('solo-v5-metering/version')::uuid;
UPDATE registry.offer_versions SET published_at = now() WHERE id = md5('retire-stale-workflows/version')::uuid;

-- Each active v5 holder: v5 ends now and v6 begins at that instant on the same
-- plan, payer and terms version (one not yet begun keeps its own start and end).
CREATE TEMPORARY TABLE solo_v5_holders ON COMMIT DROP AS
SELECT id, holder_tenant_id, holder_user_id, holder_family_member_id, payer_user_id, payment_plan_id,
       terms_version, tstzrange(greatest(lower(in_effect), now()), upper(in_effect), '[)') AS v6_in_effect
  FROM registry.entitlements
 WHERE offer_version_id = md5('solo-v5-metering/version')::uuid AND state = 'active'
   AND (upper_inf(in_effect) OR upper(in_effect) > now());

UPDATE registry.entitlements e
   SET state = 'expired', ended_reason = 'superseded by Solo v6', ended_at = now(),
       in_effect = e.in_effect * tstzrange(NULL, now())
  FROM solo_v5_holders h WHERE e.id = h.id;

INSERT INTO registry.entitlements
    (holder_tenant_id, holder_user_id, holder_family_member_id, payer_user_id, offer_version_id, payment_plan_id,
     in_effect, terms_version)
SELECT holder_tenant_id, holder_user_id, holder_family_member_id, payer_user_id,
       md5('retire-stale-workflows/version')::uuid, payment_plan_id, v6_in_effect, terms_version
  FROM solo_v5_holders;

COMMIT;
