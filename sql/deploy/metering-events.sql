-- ABOUTME: The metering ledger: one append-only row per use, in registry and every tenant schema.
-- ABOUTME: Also seeds registry's own new studio signup resource, offer and entitlement, so a signup is a use of something.

-- Deploy registry:metering-events to pg
-- requires: signup-limit-settings

BEGIN;

SET client_min_messages = 'warning';

-- Only the stripe_* columns may change after a row is written; nothing is
-- deleted. A use is lost or counted twice only if this table lets it be.
CREATE FUNCTION registry.metering_events_append_only() RETURNS trigger AS $t$
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'metering_events is append-only: a use is never deleted';
    END IF;
    -- Once Stripe has the event, what Registry says it reported is fixed.
    IF OLD.stripe_reported_at IS NOT NULL AND NEW.stripe_reported_at IS DISTINCT FROM OLD.stripe_reported_at THEN
        RAISE EXCEPTION 'metering_events is append-only: stripe_reported_at cannot change once set';
    END IF;
    IF (to_jsonb(NEW) - ARRAY['stripe_reported_at', 'stripe_report_error',
            'stripe_first_attempt_at', 'stripe_ambiguous', 'stripe_alerted_at'])
       IS DISTINCT FROM
       (to_jsonb(OLD) - ARRAY['stripe_reported_at', 'stripe_report_error',
            'stripe_first_attempt_at', 'stripe_ambiguous', 'stripe_alerted_at'])
    THEN
        RAISE EXCEPTION 'metering_events is append-only: only its stripe_* columns may change';
    END IF;
    RETURN NEW;
END;
$t$ LANGUAGE plpgsql;

-- TRUNCATE fires no row trigger, so it would empty the ledger unseen.
CREATE FUNCTION registry.metering_events_no_truncate() RETURNS trigger AS $t$
BEGIN
    RAISE EXCEPTION 'metering_events is append-only: it cannot be truncated';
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
        CONTINUE WHEN to_regclass(format('%I.entitlements', s)) IS NULL;

        EXECUTE format($f$
            CREATE TABLE %1$I.metering_events (
                id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
                entitlement_id uuid REFERENCES %1$I.entitlements (id),
                holder_tenant_id uuid NOT NULL REFERENCES %1$I.tenants (id),
                resource_id uuid REFERENCES %1$I.resources (id),
                reason text CHECK (reason IN ('no_entitlement', 'no_resource')),
                meter_key text NOT NULL
                    CHECK (meter_key IN ('email_sends', 'workflow_runs', 'tenant_signups')),
                quantity integer NOT NULL CHECK (quantity > 0),
                labels jsonb NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(labels) = 'object'),
                occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
                source_kind text NOT NULL
                    CHECK (source_kind IN ('notification', 'workflow_run', 'tenant')),
                source_id uuid NOT NULL,
                backfilled boolean NOT NULL DEFAULT false,
                stripe_reported_at timestamptz,
                stripe_report_error text,
                stripe_first_attempt_at timestamptz,
                stripe_ambiguous boolean NOT NULL DEFAULT false,
                stripe_alerted_at timestamptz,
                created_at timestamptz NOT NULL DEFAULT now(),
                CONSTRAINT metering_events_source_key UNIQUE (source_kind, source_id),
                CONSTRAINT metering_events_backfilled_unreported
                    CHECK (NOT backfilled OR stripe_reported_at IS NULL),
                -- a reason says why there is no entitlement, and only then
                CONSTRAINT metering_events_reason_iff_ungranted
                    CHECK ((entitlement_id IS NULL) = (reason IS NOT NULL)),
                -- no resource only with that reason, so a run of a workflow with no run: resource is kept
                CONSTRAINT metering_events_no_resource_reason
                    CHECK ((resource_id IS NULL) = (reason IS NOT DISTINCT FROM 'no_resource'))
            )
        $f$, s);
        EXECUTE format('CREATE INDEX metering_events_holder_resource ON %I.metering_events (holder_tenant_id, resource_id)', s);
        EXECUTE format($f$
            CREATE INDEX metering_events_unreported ON %I.metering_events (occurred_at)
             WHERE stripe_reported_at IS NULL AND NOT backfilled
        $f$, s);
        EXECUTE format($f$
            CREATE TRIGGER metering_events_append_only
                BEFORE UPDATE OR DELETE ON %I.metering_events
                FOR EACH ROW EXECUTE FUNCTION registry.metering_events_append_only()
        $f$, s);
        EXECUTE format($f$
            CREATE TRIGGER metering_events_no_truncate
                BEFORE TRUNCATE ON %I.metering_events
                FOR EACH STATEMENT EXECUTE FUNCTION registry.metering_events_no_truncate()
        $f$, s);
    END LOOP;
END $$;

-- Registry's own resource for a studio signup, held to itself: the
-- bootstrap-platform-offers shape, with ids named for this change.
INSERT INTO registry.resources (id, name, kind)
VALUES (md5('metering-events/new-studio-signup')::uuid, 'new studio signup', 'unbounded');

INSERT INTO registry.offers (id, name)
VALUES (md5('metering-events/offer')::uuid, 'Platform new studio signup');

INSERT INTO registry.offer_versions
    (id, offer_id, version, resource_id, price_cents, units_per_acceptance, per_booking_cap,
     policies, conditions)
VALUES (md5('metering-events/version')::uuid, md5('metering-events/offer')::uuid, 1,
        md5('metering-events/new-studio-signup')::uuid, 0, 1, 1,
        '{"refund": {"kind": "none"}}', '[{"kind": "holder_is_offerer"}]');

INSERT INTO registry.offer_version_payment_plans (offer_version_id, id, kind, fraction)
VALUES (md5('metering-events/version')::uuid, 'one_time', 'one_time', NULL);

UPDATE registry.offer_versions SET published_at = now()
 WHERE id = md5('metering-events/version')::uuid;

INSERT INTO registry.entitlements (id, holder_tenant_id, offer_version_id, payment_plan_id, in_effect)
VALUES (md5('metering-events/entitlement')::uuid, '00000000-0000-0000-0000-000000000000',
        md5('metering-events/version')::uuid, 'one_time', tstzrange(now(), NULL, '[)'));

COMMIT;
