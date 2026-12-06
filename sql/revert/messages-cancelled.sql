-- ABOUTME: Reverts messages-cancelled: drops messages.cancelled_at and its check from every schema.
-- ABOUTME: Cancelled messages become scheduled again, so the revert is only for a database nobody has cancelled in.

-- Revert registry:messages-cancelled from pg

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
        EXECUTE format('ALTER TABLE %I.messages DROP CONSTRAINT IF EXISTS messages_cancel_only_scheduled', s);
        EXECUTE format('ALTER TABLE %I.messages DROP COLUMN IF EXISTS cancelled_at', s);
    END LOOP;
END $$;

COMMIT;
