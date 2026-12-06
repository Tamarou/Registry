-- ABOUTME: Verify every sent email and every workflow run in registry and each tenant schema has a metering event.
-- ABOUTME: A use with no event could never be counted toward the allowance.

-- Verify registry:metering-backfill on pg

BEGIN;

DO $$
DECLARE
    s name;
    missing bigint;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        IF to_regclass(format('%I.notifications', s)) IS NOT NULL THEN
            EXECUTE format($f$SELECT count(*) FROM %I.notifications n
                               WHERE n.channel = 'email' AND n.sent_at IS NOT NULL
                                 AND NOT EXISTS (SELECT 1 FROM registry.metering_events e
                                                  WHERE e.source_kind = 'notification' AND e.source_id = n.id)$f$, s)
                INTO missing;
            IF missing > 0 THEN RAISE EXCEPTION 'schema % has % sent emails with no metering event', s, missing; END IF;
        END IF;
        IF to_regclass(format('%I.workflow_runs', s)) IS NOT NULL THEN
            EXECUTE format($f$SELECT count(*) FROM %I.workflow_runs r
                               WHERE NOT EXISTS (SELECT 1 FROM registry.metering_events e
                                                  WHERE e.source_kind = 'workflow_run' AND e.source_id = r.id)$f$, s)
                INTO missing;
            IF missing > 0 THEN RAISE EXCEPTION 'schema % has % runs with no metering event', s, missing; END IF;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
