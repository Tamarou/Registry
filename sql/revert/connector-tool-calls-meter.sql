-- ABOUTME: Removes the connector_tool_calls meter: its recorded uses, its resource, and its place in the ledger's two CHECKs.
-- ABOUTME: The recorded calls are discarded, as reverting any meter discards its uses.

-- Revert registry:connector-tool-calls-meter from pg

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
        CONTINUE WHEN to_regclass(format('%I.metering_events', s)) IS NULL;
        -- The ledger refuses deletes; lifted for this one removal, inside this transaction.
        EXECUTE format('ALTER TABLE %I.metering_events DISABLE TRIGGER metering_events_append_only', s);
        EXECUTE format($f$DELETE FROM %I.metering_events WHERE meter_key = 'connector_tool_calls' OR source_kind = 'mcp_tool_call'$f$, s);
        EXECUTE format('ALTER TABLE %I.metering_events ENABLE TRIGGER metering_events_append_only', s);
        EXECUTE format('ALTER TABLE %I.metering_events DROP CONSTRAINT metering_events_meter_key_check', s);
        EXECUTE format($f$ALTER TABLE %I.metering_events ADD CONSTRAINT metering_events_meter_key_check
            CHECK (meter_key IN ('email_sends', 'workflow_runs', 'tenant_signups'))$f$, s);
        EXECUTE format('ALTER TABLE %I.metering_events DROP CONSTRAINT metering_events_source_kind_check', s);
        EXECUTE format($f$ALTER TABLE %I.metering_events ADD CONSTRAINT metering_events_source_kind_check
            CHECK (source_kind IN ('notification', 'workflow_run', 'tenant'))$f$, s);
    END LOOP;
END $$;

DELETE FROM registry.resources WHERE id = md5('connector-tool-calls-meter/claude-connector')::uuid;

COMMIT;
