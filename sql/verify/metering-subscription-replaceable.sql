-- ABOUTME: Verify the entitlement subscription guard lets an ended subscription be replaced.
-- ABOUTME: Read from the function's source, since the rule is the guard's alone.

-- Verify registry:metering-subscription-replaceable on pg

BEGIN;

DO $$
BEGIN
    IF position('NEW.stripe_subscription_ended_at IS NULL' IN pg_get_functiondef('registry.entitlement_subscription_guard()'::regprocedure)) = 0 THEN
        RAISE EXCEPTION 'the entitlement subscription guard does not allow an ended subscription to be replaced';
    END IF;
END $$;

ROLLBACK;
