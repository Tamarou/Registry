-- ABOUTME: Verify the claude connector resource exists and every ledger accepts the connector_tool_calls meter and its source kind.
-- ABOUTME: Without them recording a tool call would fail a CHECK.

-- Verify registry:connector-tool-calls-meter on pg

BEGIN;

DO $$
DECLARE
    s name;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM registry.resources WHERE name = 'claude connector') THEN
        RAISE EXCEPTION 'registry has no claude connector resource';
    END IF;
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.metering_events', s)) IS NULL;
        IF NOT EXISTS (SELECT 1 FROM pg_constraint c
                        WHERE c.conrelid = to_regclass(format('%I.metering_events', s))
                          AND c.conname = 'metering_events_meter_key_check'
                          AND pg_get_constraintdef(c.oid) LIKE '%connector_tool_calls%') THEN
            RAISE EXCEPTION '%.metering_events does not accept connector_tool_calls', s;
        END IF;
        IF NOT EXISTS (SELECT 1 FROM pg_constraint c
                        WHERE c.conrelid = to_regclass(format('%I.metering_events', s))
                          AND c.conname = 'metering_events_source_kind_check'
                          AND pg_get_constraintdef(c.oid) LIKE '%mcp_tool_call%') THEN
            RAISE EXCEPTION '%.metering_events does not accept mcp_tool_call', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
