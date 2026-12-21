-- ABOUTME: Verify registry.tenants.message_reach exists with its CHECK, and that no tenant holds a reach outside the three.
-- ABOUTME: Fails naming the missing piece or the first tenant whose stored reach is not one of them.

-- Verify registry:tenant-message-reach on pg

BEGIN;

DO $$
DECLARE
    bad text;
BEGIN
    PERFORM 1 FROM information_schema.columns
     WHERE table_schema = 'registry' AND table_name = 'tenants' AND column_name = 'message_reach'
       AND is_nullable = 'YES';
    IF NOT FOUND THEN
        RAISE EXCEPTION 'registry.tenants lacks its nullable message_reach column';
    END IF;

    SELECT slug || ' (' || message_reach || ')' INTO bad FROM registry.tenants
     WHERE message_reach IS NOT NULL AND message_reach NOT IN ('payers', 'attendees', 'payers_and_attendees')
     ORDER BY slug LIMIT 1;
    IF bad IS NOT NULL THEN
        RAISE EXCEPTION 'tenant % holds a message reach that is not payers, attendees or payers_and_attendees', bad;
    END IF;

    PERFORM 1 FROM pg_constraint
     WHERE conrelid = 'registry.tenants'::regclass AND conname = 'tenants_message_reach_known' AND convalidated;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'registry.tenants lacks its validated tenants_message_reach_known CHECK';
    END IF;
END $$;

ROLLBACK;
