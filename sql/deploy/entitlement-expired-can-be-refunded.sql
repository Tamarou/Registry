-- ABOUTME: A booking that expired may still be refunded or lose a dispute: it moves to that state, keeping its period.
-- ABOUTME: Redefines entitlement_stamp in registry and every tenant schema; any other move out of an ended state is still refused.

-- Deploy registry:entitlement-expired-can-be-refunded to pg
-- requires: entitlement-uses-credit-only-absent

BEGIN;

SET client_min_messages = 'warning';

CREATE OR REPLACE FUNCTION registry.entitlement_stamp() RETURNS trigger
    LANGUAGE plpgsql
    AS $_$
DECLARE
    is_draft boolean;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        IF (NEW.offer_version_id, NEW.payment_plan_id, NEW.offer_id, NEW.plan_kind)
           IS DISTINCT FROM (OLD.offer_version_id, OLD.payment_plan_id, OLD.offer_id, OLD.plan_kind)
        THEN
            RAISE EXCEPTION
                'entitlement % keeps the stamp it was sold under: its offer, '
                'offer version, payment plan and its kind cannot change.', OLD.id;
        END IF;
        IF (NEW.payment_id, NEW.payment_share_cents)
           IS DISTINCT FROM (OLD.payment_id, OLD.payment_share_cents)
        THEN
            RAISE EXCEPTION
                'entitlement % keeps the payment that created it and its share: '
                'the payment link is set only at insert.', OLD.id;
        END IF;
        IF NEW.terms_version IS DISTINCT FROM OLD.terms_version THEN
            RAISE EXCEPTION
                'entitlement % keeps the terms version its booker agreed to: '
                'it is set only at insert.', OLD.id;
        END IF;
        IF NEW.transferred_from_entitlement_id IS DISTINCT FROM OLD.transferred_from_entitlement_id THEN
            RAISE EXCEPTION
                'entitlement % keeps the entitlement it was transferred from: '
                'the transfer link is set only at insert.', OLD.id;
        END IF;
        -- The one move out of an ended state: money that went back after the term
        -- expired it, which keeps when and for how long it was in effect.
        IF OLD.state = 'expired' AND NEW.state IN ('refunded', 'dispute_lost')
           AND (NEW.ended_at, NEW.in_effect) IS NOT DISTINCT FROM (OLD.ended_at, OLD.in_effect)
        THEN
            RETURN NEW;
        END IF;
        IF OLD.state <> 'active'
           AND (NEW.state, NEW.ended_at, NEW.ended_reason, NEW.in_effect)
               IS DISTINCT FROM (OLD.state, OLD.ended_at, OLD.ended_reason, OLD.in_effect)
        THEN
            RAISE EXCEPTION
                'entitlement % ended as % (%): an ended entitlement keeps its first ending.',
                OLD.id, OLD.state, OLD.ended_reason;
        END IF;
        RETURN NEW;
    END IF;
    EXECUTE format('SELECT published_at IS NULL, offer_id FROM %I.offer_versions WHERE id = $1',
                   TG_TABLE_SCHEMA) INTO is_draft, NEW.offer_id USING NEW.offer_version_id;
    -- No such plan leaves the kind NULL, which the plan foreign key refuses.
    EXECUTE format('SELECT kind FROM %I.offer_version_payment_plans
                     WHERE offer_version_id = $1 AND id = $2', TG_TABLE_SCHEMA)
       INTO NEW.plan_kind USING NEW.offer_version_id, NEW.payment_plan_id;
    IF is_draft THEN
        RAISE EXCEPTION 'offer version % is a draft: nothing is sold under it until it is published',
            NEW.offer_version_id;
    END IF;
    RETURN NEW;
END;
$_$;

-- clone_schema gave a tenant provisioned since its own copy, which its trigger
-- calls; bring each copy up to date.
DO $$
DECLARE
    s name;
BEGIN
    FOR s IN SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regprocedure(format('%I.entitlement_stamp()', s)) IS NULL;
        EXECUTE replace(pg_get_functiondef('registry.entitlement_stamp()'::regprocedure),
                        'FUNCTION registry.entitlement_stamp()',
                        format('FUNCTION %I.entitlement_stamp()', s));
    END LOOP;
END $$;

COMMIT;
