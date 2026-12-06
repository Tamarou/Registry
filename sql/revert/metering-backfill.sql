-- ABOUTME: Reverts metering-backfill: deletes the backfilled events and keeps every use recorded live.
-- ABOUTME: The ledger refuses deletes, so the append-only trigger is off for this one statement and back on after it.

-- Revert registry:metering-backfill from pg

BEGIN;

SET client_min_messages = 'warning';

ALTER TABLE registry.metering_events DISABLE TRIGGER metering_events_append_only;
DELETE FROM registry.metering_events WHERE backfilled;
ALTER TABLE registry.metering_events ENABLE TRIGGER metering_events_append_only;

COMMIT;
