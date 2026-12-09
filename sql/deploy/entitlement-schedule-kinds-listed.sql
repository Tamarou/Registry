-- ABOUTME: One schedule phase per holder and offer applies to the plan kinds listed as schedule, so a new kind is discrete until it is listed.
-- ABOUTME: Holds are indexed by resource in registry and every tenant schema, for free_units.

-- Deploy registry:entitlement-schedule-kinds-listed to pg
-- requires: entitlement-integrity-guards
--
-- Note: sql/deploy/priceops-entitlement-units.sql heads itself `requires:
-- priceops-entitlements`; the plan chains it after priceops-entitlement-one-phase.
-- That header is a comment in a deployed script, so it stays; the plan is the truth.

BEGIN;

SET client_min_messages = 'warning';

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
        -- The constraint's name is the default one clone_schema gives. The
        -- plan kinds are: one_time and instalments buy seats (discrete);
        -- percentage_of_sales is a schedule. t/database/plan-kinds-classified.t
        -- fails until a kind added to the plans' CHECK is classified here.
        EXECUTE format($f$
            ALTER TABLE %1$I.entitlements
                DROP CONSTRAINT entitlements_coalesce_offer_id_in_effect_excl,
                ADD CONSTRAINT entitlements_coalesce_offer_id_in_effect_excl EXCLUDE USING gist (
                    (coalesce(holder_user_id, holder_family_member_id, holder_tenant_id)) WITH =,
                    offer_id WITH =,
                    in_effect WITH &&
                ) WHERE (plan_kind = 'percentage_of_sales')
        $f$, s);
        EXECUTE format('CREATE INDEX IF NOT EXISTS holds_resource_id_idx ON %I.holds (resource_id)', s);
    END LOOP;
END $$;

COMMIT;
