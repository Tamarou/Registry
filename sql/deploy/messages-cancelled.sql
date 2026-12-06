-- ABOUTME: Adds messages.cancelled_at, so staff can cancel a scheduled message before it is sent.
-- ABOUTME: In registry and every tenant schema; a message can only be cancelled while scheduled and unsent.

-- Deploy registry:messages-cancelled to pg
-- requires: solo-v5-metering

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
        CONTINUE WHEN to_regclass(format('%I.messages', s)) IS NULL;
        EXECUTE format('ALTER TABLE %I.messages ADD COLUMN cancelled_at timestamptz', s);
        EXECUTE format($f$ALTER TABLE %I.messages ADD CONSTRAINT messages_cancel_only_scheduled
            CHECK (cancelled_at IS NULL OR (scheduled_for IS NOT NULL AND sent_at IS NULL))$f$, s);
    END LOOP;
END $$;

COMMIT;
