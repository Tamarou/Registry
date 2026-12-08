-- ABOUTME: Removes the Stripe Customer and $0 subscription columns; refuses once any is stored, since Stripe holds them.
-- ABOUTME: In registry and every tenant schema.

-- Revert registry:metering-stripe-customers from pg

BEGIN;

SET client_min_messages = 'warning';

DO $$
DECLARE
    s name;
    n bigint;
BEGIN
    SELECT count(*) INTO n FROM registry.tenants WHERE stripe_customer_id IS NOT NULL;
    IF n > 0 THEN
        RAISE EXCEPTION 'cannot revert metering-stripe-customers: % tenants have a Stripe customer', n;
    END IF;
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.entitlements', s)) IS NULL;
        EXECUTE format('SELECT count(*) FROM %I.entitlements WHERE stripe_subscription_id IS NOT NULL', s) INTO n;
        IF n > 0 THEN
            RAISE EXCEPTION 'cannot revert metering-stripe-customers: schema % has Stripe subscriptions', s;
        END IF;
        EXECUTE format('DROP TRIGGER entitlements_subscription_guard ON %I.entitlements', s);
        EXECUTE format($f$
            ALTER TABLE %I.entitlements
                DROP COLUMN stripe_subscription_id,
                DROP COLUMN stripe_subscription_ended_at
        $f$, s);
        -- A tenant cloned since deploy carries its own copy of the function.
        IF s != 'registry' THEN
            EXECUTE format('DROP FUNCTION IF EXISTS %I.entitlement_subscription_guard()', s);
        END IF;
    END LOOP;
END $$;

DROP FUNCTION registry.entitlement_subscription_guard();
ALTER TABLE registry.tenants DROP COLUMN stripe_customer_id;

COMMIT;
