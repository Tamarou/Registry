-- Verify registry:own-workflow-run-rights on pg

BEGIN;

DO $$
DECLARE
    s name;
BEGIN
    FOR s IN SELECT slug FROM registry.tenants WHERE slug != 'registry' LOOP
        CONTINUE WHEN to_regclass(format('%I.entitlements', s)) IS NULL;
        IF NOT EXISTS (SELECT 1 FROM pg_constraint
                        WHERE conrelid = format('%I.entitlements', s)::regclass
                          AND conname = 'entitlements_holder_tenant_id_fkey'
                          AND confrelid = 'registry.tenants'::regclass) THEN
            RAISE EXCEPTION '%.entitlements.holder_tenant_id does not reference registry.tenants', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
