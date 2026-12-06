-- ABOUTME: Verify the entitlement subscription guard, in registry and every tenant copy, lets an ended subscription be replaced.
-- ABOUTME: Read from each function's source, since the rule is the guard's alone.

-- Verify registry:metering-subscription-replaceable on pg

BEGIN;

DO $$
DECLARE
    s name;
BEGIN
    FOR s IN SELECT 'registry'::name UNION ALL SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regprocedure(format('%I.entitlement_subscription_guard()', s)) IS NULL;
        IF position('NEW.stripe_subscription_id IS DISTINCT FROM OLD.stripe_subscription_id
       AND NOT' IN pg_get_functiondef(format('%I.entitlement_subscription_guard()', s)::regprocedure)) = 0 THEN
            RAISE EXCEPTION 'the entitlement subscription guard of % does not allow an ended subscription to be replaced', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
