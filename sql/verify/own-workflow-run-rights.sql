-- ABOUTME: Verify each tenant schema's entitlements name their holder in registry.tenants, and the tenant holds run:<slug> for each workflow it authored.
-- ABOUTME: Checked per tenant schema; a failure here stops the deploy (sqitch.conf sets deploy.verify).

-- Verify registry:own-workflow-run-rights on pg

BEGIN;

DO $$
DECLARE
    s name;
    bad text;
BEGIN
    FOR s IN SELECT slug FROM registry.tenants WHERE slug != 'registry' LOOP
        CONTINUE WHEN to_regclass(format('%I.entitlements', s)) IS NULL;
        IF NOT EXISTS (SELECT 1 FROM pg_constraint
                        WHERE conrelid = format('%I.entitlements', s)::regclass
                          AND conname = 'entitlements_holder_tenant_id_fkey'
                          AND confrelid = 'registry.tenants'::regclass) THEN
            RAISE EXCEPTION '%.entitlements.holder_tenant_id does not reference registry.tenants', s;
        END IF;
        CONTINUE WHEN to_regclass(format('%I.workflows', s)) IS NULL;
        -- Each workflow the tenant authored is one it can run: it holds run:<slug> in its own schema,
        -- by the same test Registry::DAO::Tenant->holds applies in registry.
        EXECUTE format($q$
            SELECT string_agg(w.slug, ', ' ORDER BY w.slug) FROM %1$I.workflows w
             WHERE w.authored_by = %1$L
               AND NOT EXISTS (
                   SELECT 1 FROM %1$I.entitlements e
                     JOIN %1$I.offer_versions v ON v.id = e.offer_version_id
                     JOIN %1$I.resources r      ON r.id = v.resource_id
                         OR r.id IN (SELECT x.resource_id FROM %1$I.offer_version_resources x
                                      WHERE x.offer_version_id = v.id)
                    WHERE e.holder_tenant_id = (SELECT id FROM registry.tenants WHERE slug = %1$L)
                      AND r.name = 'run:' || w.slug
                      AND e.state = 'active' AND e.in_effect && tstzrange(now(), now(), '[]'))$q$, s) INTO bad;
        IF bad IS NOT NULL THEN
            RAISE EXCEPTION '% authored workflows it holds no run right to: %', s, bad;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
