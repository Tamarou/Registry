-- ABOUTME: An entitlement's Stripe subscription, once recorded as ended, may be replaced by a new one for the same entitlement.
-- ABOUTME: A live subscription id is still never overwritten, and the end is still stamped once for the subscription it ended.

-- Deploy registry:metering-subscription-replaceable to pg
-- requires: metering-stripe-customers

BEGIN;

SET client_min_messages = 'warning';

-- Stripe's ids are set once, from NULL. The one way out is Stripe's own end: a subscription cancelled
-- outside Registry is recorded as ended, and a replacement then takes its place, clearing the end.
CREATE OR REPLACE FUNCTION registry.entitlement_subscription_guard() RETURNS trigger AS $t$
BEGIN
    IF OLD.stripe_subscription_id IS NOT NULL
       AND NEW.stripe_subscription_id IS DISTINCT FROM OLD.stripe_subscription_id
       AND NOT ( OLD.stripe_subscription_ended_at IS NOT NULL
                 AND NEW.stripe_subscription_id IS NOT NULL
                 AND NEW.stripe_subscription_ended_at IS NULL )
    THEN
        RAISE EXCEPTION 'entitlement % keeps the Stripe subscription it was given', OLD.id;
    END IF;
    IF OLD.stripe_subscription_ended_at IS NOT NULL
       AND NEW.stripe_subscription_ended_at IS DISTINCT FROM OLD.stripe_subscription_ended_at
       AND NOT ( NEW.stripe_subscription_ended_at IS NULL
                 AND NEW.stripe_subscription_id IS NOT NULL
                 AND NEW.stripe_subscription_id IS DISTINCT FROM OLD.stripe_subscription_id )
    THEN
        RAISE EXCEPTION 'entitlement % keeps the time its Stripe subscription ended', OLD.id;
    END IF;
    IF NEW.stripe_subscription_ended_at IS NOT NULL AND NEW.stripe_subscription_id IS NULL THEN
        RAISE EXCEPTION 'entitlement % has no Stripe subscription to have ended', OLD.id;
    END IF;
    RETURN NEW;
END;
$t$ LANGUAGE plpgsql;

-- clone_schema gave each tenant its own copy of the function, and its trigger calls that copy.
DO $$
DECLARE
    s name;
BEGIN
    FOR s IN SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regprocedure(format('%I.entitlement_subscription_guard()', s)) IS NULL;
        EXECUTE replace( pg_get_functiondef('registry.entitlement_subscription_guard()'::regprocedure),
            'registry.entitlement_subscription_guard', format('%I.entitlement_subscription_guard', s) );
    END LOOP;
END $$;

COMMIT;
