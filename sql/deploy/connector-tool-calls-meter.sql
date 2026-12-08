-- ABOUTME: An unpriced connector_tool_calls meter: every successful MCP tool call is one use of registry's claude connector resource.
-- ABOUTME: The ledger's two CHECKs gain the meter and its source kind in every schema; offer_version_meters is left alone, so nothing can price it.

-- Deploy registry:connector-tool-calls-meter to pg
-- requires: copy-user-resets-finances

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
        EXECUTE format('ALTER TABLE %I.metering_events DROP CONSTRAINT metering_events_meter_key_check', s);
        EXECUTE format($f$ALTER TABLE %I.metering_events ADD CONSTRAINT metering_events_meter_key_check
            CHECK (meter_key IN ('email_sends', 'workflow_runs', 'tenant_signups', 'connector_tool_calls'))$f$, s);
        EXECUTE format('ALTER TABLE %I.metering_events DROP CONSTRAINT metering_events_source_kind_check', s);
        EXECUTE format($f$ALTER TABLE %I.metering_events ADD CONSTRAINT metering_events_source_kind_check
            CHECK (source_kind IN ('notification', 'workflow_run', 'tenant', 'mcp_tool_call'))$f$, s);
    END LOOP;
END $$;

-- Held by no offer or entitlement, so each use is stored ungranted and Stripe is never told of it.
INSERT INTO registry.resources (id, name, kind)
VALUES (md5('connector-tool-calls-meter/claude-connector')::uuid, 'claude connector', 'unbounded');

COMMIT;
