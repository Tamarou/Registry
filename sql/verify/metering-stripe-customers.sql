-- ABOUTME: Verify tenants have stripe_customer_id and every schema's entitlements have a subscription id, its end and the guard.
-- ABOUTME: Without them a Stripe id could be lost, overwritten, or stamped ended for a subscription that was never made.

-- Verify registry:metering-stripe-customers on pg

BEGIN;

SELECT stripe_customer_id FROM registry.tenants WHERE false;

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
        IF (SELECT count(*) FROM information_schema.columns
             WHERE table_schema = s::text AND table_name = 'entitlements'
               AND column_name IN ('stripe_subscription_id', 'stripe_subscription_ended_at')) <> 2
           OR NOT EXISTS (SELECT 1 FROM pg_trigger
                           WHERE tgrelid = to_regclass(format('%I.entitlements', s))
                             AND tgname = 'entitlements_subscription_guard')
        THEN
            RAISE EXCEPTION 'schema % lacks the entitlement subscription columns or their guard', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
