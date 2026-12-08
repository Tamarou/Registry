-- ABOUTME: Restores the set-once guard on an entitlement's Stripe subscription id and its end, in registry and every tenant copy.
-- ABOUTME: A replaced subscription's id is kept nowhere, so there is nothing to refuse over.

-- Revert registry:metering-subscription-replaceable from pg

BEGIN;

SET client_min_messages = 'warning';

CREATE OR REPLACE FUNCTION registry.entitlement_subscription_guard() RETURNS trigger AS $t$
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
    FOR s IN SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regprocedure(format('%I.entitlement_subscription_guard()', s)) IS NULL;
        EXECUTE replace( pg_get_functiondef('registry.entitlement_subscription_guard()'::regprocedure),
            'registry.entitlement_subscription_guard', format('%I.entitlement_subscription_guard', s) );
    END LOOP;
END $$;

COMMIT;
