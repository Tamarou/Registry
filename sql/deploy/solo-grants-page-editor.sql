-- ABOUTME: Publishes Solo v7: v6's terms and set, with the run right to the page editor and without that to the deleted template editor.
-- ABOUTME: Moves each active v6 holder onto it, and puts Pages last in each admin-dashboard menu that is the default; another is kept and named.

-- Deploy registry:solo-grants-page-editor to pg
-- requires: magic-link-code-tries
-- (logically it needs retire-stale-workflows, which publishes Solo v6)

BEGIN;

-- No client_min_messages = warning here: the NOTICE is the deploy's report of the menus it kept.

-- The release still serving takes signups meanwhile. One that is still open has accepted v6 and copied the old
-- menu, and nothing below would see its tenant. This waits for it, and holds the next until all is in place.
LOCK TABLE registry.tenants IN SHARE ROW EXCLUSIVE MODE;

DO $$
DECLARE
    paid text;
BEGIN
    -- FOR UPDATE waits for whoever is accepting v6 now, who then is a holder to move.
    PERFORM 1 FROM registry.offer_versions
      WHERE id = md5('retire-stale-workflows/version')::uuid AND published_at IS NOT NULL AND superseded_at IS NULL
        FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'cannot supersede Solo v6: it is not Solo''s current version';
    END IF;
    -- The payment link is set only at insert, so a moved holder would lose it.
    SELECT string_agg(DISTINCT coalesce(t.slug, coalesce(e.holder_user_id, e.holder_family_member_id)::text), ', ')
      INTO paid
      FROM registry.entitlements e LEFT JOIN registry.tenants t ON t.id = e.holder_tenant_id
     WHERE e.offer_version_id = md5('retire-stale-workflows/version')::uuid
       AND e.state = 'active' AND e.payment_id IS NOT NULL;
    IF paid IS NOT NULL THEN
        RAISE EXCEPTION 'cannot move Solo v6 holders [%] to v7: their entitlements link a payment', paid;
    END IF;
END $$;

-- There wherever the workflow was imported, and reused by its name. A fresh database is migrated before the
-- import, so it is made here, with an id by which the revert knows it.
INSERT INTO registry.resources (id, name, kind)
SELECT md5('solo-grants-page-editor/resource')::uuid, 'run:page-editor', 'unbounded'
 WHERE NOT EXISTS (SELECT 1 FROM registry.resources WHERE name = 'run:page-editor');

-- v7 as a draft on v6's terms, all of them, because its holders move without agreeing again.
INSERT INTO registry.offer_versions
    (id, offer_id, version, resource_id, price_cents, currency, units_per_acceptance, per_booking_cap,
     policies, conditions, class_project_id)
SELECT md5('solo-grants-page-editor/version')::uuid, v.offer_id,
       (SELECT max(version) + 1 FROM registry.offer_versions WHERE offer_id = v.offer_id), v.resource_id,
       v.price_cents, v.currency, v.units_per_acceptance, v.per_booking_cap, v.policies, v.conditions,
       v.class_project_id
  FROM registry.offer_versions v WHERE v.id = md5('retire-stale-workflows/version')::uuid;

INSERT INTO registry.offer_version_payment_plans
    (offer_version_id, id, kind, fraction, count, cadence, surcharge_pct)
SELECT md5('solo-grants-page-editor/version')::uuid, id, kind, fraction, count, cadence, surcharge_pct
  FROM registry.offer_version_payment_plans
 WHERE offer_version_id = md5('retire-stale-workflows/version')::uuid;

-- Without Stripe's ids, which the meter billing job makes for each version.
INSERT INTO registry.offer_version_meters (offer_version_id, meter_key, labels, unit_price_cents, currency)
SELECT md5('solo-grants-page-editor/version')::uuid, meter_key, labels, unit_price_cents, currency
  FROM registry.offer_version_meters
 WHERE offer_version_id = md5('retire-stale-workflows/version')::uuid;

-- retire-template-editor deleted the template editor and left its right to this version.
INSERT INTO registry.offer_version_resources (offer_version_id, resource_id)
SELECT md5('solo-grants-page-editor/version')::uuid, r.id
  FROM registry.resources r
 WHERE r.name = 'run:page-editor'
    OR r.name <> 'run:template-editor'
   AND r.id IN (SELECT resource_id FROM registry.offer_version_resources
                 WHERE offer_version_id = md5('retire-stale-workflows/version')::uuid);

-- One current version per offer: v6 steps down before v7 is published.
UPDATE registry.offer_versions SET superseded_at = now() WHERE id = md5('retire-stale-workflows/version')::uuid;
UPDATE registry.offer_versions SET published_at = now() WHERE id = md5('solo-grants-page-editor/version')::uuid;

-- Each active v6 holder: v6 ends now and v7 begins at that instant on the same
-- plan, payer and terms version (one not yet begun keeps its own start and end).
-- Their copies of the workflow come with the sweep after the deploy (reconcile_granted_workflows).
CREATE TEMPORARY TABLE solo_v6_holders ON COMMIT DROP AS
SELECT id, holder_tenant_id, holder_user_id, holder_family_member_id, payer_user_id, payment_plan_id,
       terms_version, tstzrange(greatest(lower(in_effect), now()), upper(in_effect), '[)') AS v7_in_effect
  FROM registry.entitlements
 WHERE offer_version_id = md5('retire-stale-workflows/version')::uuid AND state = 'active'
   AND (upper_inf(in_effect) OR upper(in_effect) > now());

UPDATE registry.entitlements e
   SET state = 'expired', ended_reason = 'superseded by Solo v7', ended_at = now(),
       in_effect = e.in_effect * tstzrange(NULL, now())
  FROM solo_v6_holders h WHERE e.id = h.id;

INSERT INTO registry.entitlements
    (holder_tenant_id, holder_user_id, holder_family_member_id, payer_user_id, offer_version_id, payment_plan_id,
     in_effect, terms_version)
SELECT holder_tenant_id, holder_user_id, holder_family_member_id, payer_user_id,
       md5('solo-grants-page-editor/version')::uuid, payment_plan_id, v7_in_effect, terms_version
  FROM solo_v6_holders;

-- `workflow import` leaves an existing workflow alone, and so does the sweep a tenant's copy, so the YAML's menu
-- reaches no stored row. The menu shows only what the viewer may start, so an entry whose workflow is not there
-- yet is hidden until it is.
DO $$
DECLARE
    entry       constant jsonb := '{"slug": "page-editor", "label": "Pages", "group": "Site"}';
    old_default constant jsonb := '{
        "home_for": ["admin", "staff"],
        "home_rank": 10,
        "menu": [
            {"slug": "in-studio-day-view",    "label": "Day view",        "group": "Today"},
            {"slug": "makeup-booking",        "label": "Make-up booking", "group": "Today"},
            {"slug": "program-setup",         "label": "Program setup",   "group": "Programs"},
            {"slug": "in-studio-class-setup", "label": "Class setup",     "group": "Programs"},
            {"slug": "in-studio-schedule",    "label": "Class schedule",  "group": "Programs"},
            {"slug": "location-management",   "label": "Locations",       "group": "Programs"},
            {"slug": "user-creation",         "label": "People",          "group": "People"},
            {"slug": "offer-publishing",      "label": "Payments",        "group": "Money"},
            {"slug": "entitlement-decision",  "label": "Requests",        "group": "Money"}
        ]
    }';
    s    name;
    kept boolean;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.workflows', s)) IS NULL
                   OR to_regclass(format('%I.workflow_steps', s)) IS NULL;

        EXECUTE format($f$
            UPDATE %1$I.workflow_steps st SET metadata = jsonb_insert(st.metadata, '{menu,-1}', $1, true)
              FROM %1$I.workflows w
             WHERE w.id = st.workflow_id AND w.slug = 'admin-dashboard' AND st.slug = w.first_step
               AND st.metadata = $2
        $f$, s) USING entry, old_default;

        EXECUTE format($f$
            SELECT EXISTS (SELECT 1 FROM %1$I.workflow_steps st JOIN %1$I.workflows w ON w.id = st.workflow_id
                            WHERE w.slug = 'admin-dashboard' AND st.slug = w.first_step
                              AND (st.metadata -> 'menu' @> '[{"slug": "page-editor"}]') IS NOT TRUE)
        $f$, s) INTO kept;
        IF kept THEN
            RAISE NOTICE 'solo-grants-page-editor: kept %.admin-dashboard, whose home differs from the default. To add the page editor to its menu once this release runs, save what `registry home show % admin-dashboard` prints, add { "slug": "page-editor", "label": "Pages", "group": "Site" } to its "menu", and run `registry home set % admin-dashboard <file>`', s, s, s;
        END IF;
    END LOOP;
END $$;

COMMIT;
