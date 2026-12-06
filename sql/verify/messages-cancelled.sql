-- ABOUTME: Verify every schema with messages has cancelled_at and the check that only a scheduled, unsent message may carry it.
-- ABOUTME: Without them a sent message could be marked cancelled, or a cancelled one sent.

-- Verify registry:messages-cancelled on pg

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
        CONTINUE WHEN to_regclass(format('%I.messages', s)) IS NULL;
        IF NOT EXISTS (SELECT 1 FROM pg_attribute WHERE attrelid = to_regclass(format('%I.messages', s))
                          AND attname = 'cancelled_at' AND NOT attisdropped)
           OR NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = to_regclass(format('%I.messages', s))
                             AND conname = 'messages_cancel_only_scheduled') THEN
            RAISE EXCEPTION 'schema %: messages lacks cancelled_at or messages_cancel_only_scheduled', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
