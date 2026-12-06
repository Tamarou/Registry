-- ABOUTME: Records the sent emails and workflow runs that already exist, in registry and every tenant schema, as backfilled metering events.
-- ABOUTME: They are never reported to Stripe, and the 200 bulk-email allowance counts the bulk mail a studio sent before it verified a domain.

-- Deploy registry:metering-backfill to pg
-- requires: metering-events

BEGIN;

SET client_min_messages = 'warning';

DO $$
DECLARE
    s name;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        IF to_regclass(format('%I.notifications', s)) IS NOT NULL THEN
            -- Solo v1-v4 never granted email sending, so no entitlement. A bulk
            -- email counts toward the allowance unless a domain was verified by then.
            EXECUTE format($f$
                INSERT INTO registry.metering_events
                    (holder_tenant_id, resource_id, reason, meter_key, quantity, labels, occurred_at,
                     source_kind, source_id, backfilled)
                SELECT t.id, r.id, 'no_entitlement', 'email_sends', 1,
                       jsonb_build_object('type', n.type::text, 'bulk', b.bulk,
                           'counts_toward_allowance', b.bulk AND NOT EXISTS (
                               SELECT 1 FROM registry.tenant_domains d
                                WHERE d.tenant_id = t.id AND d.status = 'verified'
                                  AND d.verified_at <= n.sent_at)),
                       n.sent_at, 'notification', n.id, true
                  FROM %1$I.notifications n
                 CROSS JOIN registry.tenants t
                 CROSS JOIN registry.resources r
                 CROSS JOIN LATERAL (SELECT n.type::text IN ('message_announcement', 'message_update') AS bulk) b
                 WHERE t.slug = %1$L AND r.name = 'email sending'
                   AND n.channel = 'email' AND n.sent_at IS NOT NULL
                ON CONFLICT (source_kind, source_id) DO NOTHING
            $f$, s);
        END IF;

        IF to_regclass(format('%I.workflow_runs', s)) IS NOT NULL THEN
            -- The right a run used is run:<slug> when registry has the workflow,
            -- else the right to create workflows (WorkflowRun->_run_right). The
            -- entitlement is the holder's, held when the run began (the rule
            -- Entitlement->held_at_start_sql states) and granting that resource.
            EXECUTE format($f$
                INSERT INTO registry.metering_events
                    (holder_tenant_id, resource_id, entitlement_id, reason, meter_key, quantity, labels,
                     occurred_at, source_kind, source_id, backfilled)
                SELECT t.id, r.id, e.id,
                       CASE WHEN r.id IS NULL THEN 'no_resource' WHEN e.id IS NULL THEN 'no_entitlement' END,
                       'workflow_runs', 1, jsonb_build_object('workflow', w.slug),
                       wr.created_at, 'workflow_run', wr.id, true
                  FROM %1$I.workflow_runs wr
                  JOIN %1$I.workflows w ON w.id = wr.workflow_id
                 CROSS JOIN registry.tenants t
                 CROSS JOIN LATERAL (SELECT CASE WHEN EXISTS (
                         SELECT 1 FROM registry.workflows rw
                          WHERE lower(regexp_replace(rw.slug, '^\s+|\s+$', '', 'g'))
                                = lower(regexp_replace(w.slug, '^\s+|\s+$', '', 'g')))
                       THEN 'run:' || w.slug ELSE 'run:workflow-creation' END AS name) rn
                  LEFT JOIN registry.resources r ON r.name = rn.name
                  LEFT JOIN LATERAL (
                        SELECT en.id FROM registry.entitlements en
                          JOIN registry.offer_versions v ON v.id = en.offer_version_id
                         WHERE en.holder_tenant_id = t.id
                           AND en.state IN ('active', 'expired') AND en.in_effect @> wr.created_at
                           AND (v.resource_id = r.id OR EXISTS (
                                 SELECT 1 FROM registry.offer_version_resources s
                                  WHERE s.offer_version_id = v.id AND s.resource_id = r.id))
                         ORDER BY lower(en.in_effect), en.id LIMIT 1) e ON true
                 WHERE t.slug = %1$L
                ON CONFLICT (source_kind, source_id) DO NOTHING
            $f$, s);
        END IF;
    END LOOP;
END $$;

COMMIT;
