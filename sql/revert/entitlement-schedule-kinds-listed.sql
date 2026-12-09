-- ABOUTME: Restore the exclusion's deny-list predicate and drop the holds index by resource.
-- ABOUTME: Every plan kind but one_time and instalments is a schedule again.

-- Revert registry:entitlement-schedule-kinds-listed from pg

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
        EXECUTE format($f$
            ALTER TABLE %1$I.entitlements
                DROP CONSTRAINT entitlements_coalesce_offer_id_in_effect_excl,
                ADD CONSTRAINT entitlements_coalesce_offer_id_in_effect_excl EXCLUDE USING gist (
                    (coalesce(holder_user_id, holder_family_member_id, holder_tenant_id)) WITH =,
                    offer_id WITH =,
                    in_effect WITH &&
                ) WHERE (plan_kind NOT IN ('one_time', 'instalments'))
        $f$, s);
        EXECUTE format('DROP INDEX IF EXISTS %I.holds_resource_id_idx', s);
    END LOOP;
END $$;

COMMIT;
