-- ABOUTME: A use may name a make-up credit only when its mark is absent: only an absence earns one.
-- ABOUTME: Built in registry and every tenant schema.

-- Deploy registry:entitlement-uses-credit-only-absent to pg
-- requires: waitlist-offer-lapse-notification-types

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
        CONTINUE WHEN to_regclass(format('%I.entitlement_uses', s)) IS NULL;
        EXECUTE format($f$
            ALTER TABLE %1$I.entitlement_uses
                ADD CONSTRAINT entitlement_uses_credit_only_absent
                    CHECK (credit_entitlement_id IS NULL OR mark = 'absent')
        $f$, s);
    END LOOP;
END $$;

COMMIT;
