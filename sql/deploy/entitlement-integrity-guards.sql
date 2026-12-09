-- ABOUTME: An entitlement's payer is never its holder and a child's is always named; only the lifecycle shortens an active period.
-- ABOUTME: The stamp trigger refuses a future ending and an unsanctioned shortening; the payer CHECKs are added in registry and every tenant schema.

-- Deploy registry:entitlement-integrity-guards to pg
-- requires: connector-tool-calls-meter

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
        -- An ending closes the period at a time already past: a future
        -- ended_at is out of effect at once yet would keep blocking a new phase.
        IF NEW.ended_at IS DISTINCT FROM OLD.ended_at AND NEW.ended_at > clock_timestamp() THEN
            RAISE EXCEPTION
                'entitlement % cannot end at %: that is in the future.', OLD.id, NEW.ended_at;
        END IF;
        -- An active period shortens only by ending (the state moves) or by an
        -- in-place change, which says so for its own transaction; a raw UPDATE
        -- would free the units without ending anything. The setting's name
        -- avoids the schema prefix, which clone_schema strips from a tenant's copy.
        IF OLD.state = 'active' AND NEW.state = 'active' AND NOT NEW.in_effect @> OLD.in_effect
           AND coalesce(current_setting('priceops.period_change', true), '') <> 'on'
        THEN
            RAISE EXCEPTION
                'entitlement % is active: only ending it or an in-place change may shorten its period.', OLD.id;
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

DO $$
DECLARE
    s name;
    bad text;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.entitlements', s)) IS NULL;
        -- A child's place with no payer takes whoever paid for it.
        EXECUTE format($f$
            UPDATE %1$I.entitlements e SET payer_user_id = p.user_id
              FROM %1$I.payments p
             WHERE p.id = e.payment_id AND e.payer_user_id IS NULL
               AND e.holder_family_member_id IS NOT NULL AND p.user_id IS NOT NULL
        $f$, s);
        -- What is left is for a person to decide: name it rather than fail on the CHECK.
        EXECUTE format($f$
            SELECT string_agg(id::text, ', ' ORDER BY id) FROM (
                SELECT id FROM %1$I.entitlements
                 WHERE (holder_family_member_id IS NOT NULL AND payer_user_id IS NULL)
                    OR payer_user_id = holder_user_id
                 ORDER BY id LIMIT 20) v
        $f$, s) INTO bad;
        IF bad IS NOT NULL THEN
            RAISE EXCEPTION 'entitlement-integrity-guards: schema % has entitlements with no payer on a child''s place, or paid for by their own holder: % (first 20); set their payer_user_id and deploy again', s, bad;
        END IF;
        -- Named, so every schema words its refusal alike.
        EXECUTE format($f$
            ALTER TABLE %1$I.entitlements
                ADD CONSTRAINT entitlements_child_has_payer
                    CHECK (holder_family_member_id IS NULL OR payer_user_id IS NOT NULL),
                ADD CONSTRAINT entitlements_payer_not_holder
                    CHECK (payer_user_id <> holder_user_id)
        $f$, s);
    END LOOP;
END $$;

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
