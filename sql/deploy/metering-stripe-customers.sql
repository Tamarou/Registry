-- ABOUTME: A tenant holder's Stripe Customer and an entitlement's $0 metered subscription are stored once, as Stripe returned them.
-- ABOUTME: tenants.stripe_customer_id in registry; stripe_subscription_id and its end on entitlements in registry and every tenant schema.

-- Deploy registry:metering-stripe-customers to pg
-- requires: solo-v5-metering

BEGIN;

SET client_min_messages = 'warning';

ALTER TABLE registry.tenants ADD COLUMN stripe_customer_id text UNIQUE;

-- Stripe's ids are set once, from NULL; the end is stamped once, and only for a subscription there is.
CREATE FUNCTION registry.entitlement_subscription_guard() RETURNS trigger AS $t$
BEGIN
    IF OLD.stripe_subscription_id IS NOT NULL
       AND NEW.stripe_subscription_id IS DISTINCT FROM OLD.stripe_subscription_id
    THEN
        RAISE EXCEPTION 'entitlement % keeps the Stripe subscription it was given', OLD.id;
    END IF;
    IF OLD.stripe_subscription_ended_at IS NOT NULL
       AND NEW.stripe_subscription_ended_at IS DISTINCT FROM OLD.stripe_subscription_ended_at
    THEN
        RAISE EXCEPTION 'entitlement % keeps the time its Stripe subscription ended', OLD.id;
    END IF;
    IF NEW.stripe_subscription_ended_at IS NOT NULL AND NEW.stripe_subscription_id IS NULL THEN
        RAISE EXCEPTION 'entitlement % has no Stripe subscription to have ended', OLD.id;
    END IF;
    RETURN NEW;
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
            ALTER TABLE %I.entitlements
                ADD COLUMN stripe_subscription_id text UNIQUE,
                ADD COLUMN stripe_subscription_ended_at timestamptz
        $f$, s);
        EXECUTE format($f$
            CREATE TRIGGER entitlements_subscription_guard
                BEFORE UPDATE ON %I.entitlements
                FOR EACH ROW EXECUTE FUNCTION registry.entitlement_subscription_guard()
        $f$, s);
    END LOOP;
END $$;

COMMIT;
