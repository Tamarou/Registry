-- ABOUTME: Verify every schema has the metering ledger with its append-only trigger, and registry holds new studio signup.
-- ABOUTME: Without them a use could be recorded twice, edited, or a signup have nothing to be recorded against.

-- Verify registry:metering-events on pg

BEGIN;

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
        IF to_regclass(format('%I.metering_events', s)) IS NULL
           OR NOT EXISTS (SELECT 1 FROM pg_trigger
                           WHERE tgrelid = to_regclass(format('%I.metering_events', s))
                             AND tgname = 'metering_events_append_only')
           OR NOT EXISTS (SELECT 1 FROM pg_trigger
                           WHERE tgrelid = to_regclass(format('%I.metering_events', s))
                             AND tgname = 'metering_events_no_truncate')
        THEN
            RAISE EXCEPTION 'schema % lacks the metering ledger or its append-only trigger', s;
        END IF;
    END LOOP;
    IF NOT EXISTS (SELECT 1 FROM registry.entitlements e
                     JOIN registry.offer_versions v ON v.id = e.offer_version_id
                     JOIN registry.resources r ON r.id = v.resource_id
                    WHERE r.name = 'new studio signup' AND v.published_at IS NOT NULL
                      AND e.holder_tenant_id = '00000000-0000-0000-0000-000000000000')
    THEN
        RAISE EXCEPTION 'registry does not hold new studio signup';
    END IF;
END $$;

ROLLBACK;
