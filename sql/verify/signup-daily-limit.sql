-- ABOUTME: Verify new studio signup carries its daily limit, and every schema's waitlist and notifications take a person with no account.
-- ABOUTME: Without them the limit would not exist, or a signup waitlister could not be stored or written to.

-- Verify registry:signup-daily-limit on pg

BEGIN;

DO $$
DECLARE
    s name;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM registry.resources
                    WHERE id = md5('metering-events/new-studio-signup')::uuid
                      AND limits @> '[{"meter": "tenant_signups", "units": 10, "when_full": "waitlist"}]') THEN
        RAISE EXCEPTION 'new studio signup has no daily limit';
    END IF;
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        IF to_regclass(format('%I.waitlist_entries', s)) IS NOT NULL AND NOT EXISTS (
               SELECT 1 FROM pg_constraint
                WHERE conrelid = to_regclass(format('%I.waitlist_entries', s)) AND conname = 'waitlist_entries_one_holder_kind') THEN
            RAISE EXCEPTION 'schema % lacks the signup waitlist entry shape', s;
        END IF;
        IF to_regclass(format('%I.notifications', s)) IS NOT NULL AND NOT EXISTS (
               SELECT 1 FROM pg_constraint
                WHERE conrelid = to_regclass(format('%I.notifications', s)) AND conname = 'notifications_one_recipient') THEN
            RAISE EXCEPTION 'schema % lacks notifications to an address with no account', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
