-- ABOUTME: Reverts signup-daily-limit: takes the limit off new studio signup and the signup columns off every schema.
-- ABOUTME: Refuses while a signup entry or a notification to an address with no account exists, since dropping them would lose it.

-- Revert registry:signup-daily-limit from pg

BEGIN;

SET client_min_messages = 'warning';

DO $$
DECLARE
    s name;
    n bigint;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        IF to_regclass(format('%I.waitlist_entries', s)) IS NOT NULL THEN
            EXECUTE format('SELECT count(*) FROM %I.waitlist_entries WHERE family_member_id IS NULL', s) INTO n;
            IF n > 0 THEN
                RAISE EXCEPTION 'cannot revert signup-daily-limit: schema % has signup waitlist entries', s;
            END IF;
            EXECUTE format($f$
                ALTER TABLE %I.waitlist_entries
                    DROP CONSTRAINT waitlist_entries_offer_is_held,
                    DROP CONSTRAINT waitlist_entries_one_holder_kind
            $f$, s);
            EXECUTE format($f$
                ALTER TABLE %I.waitlist_entries
                    DROP COLUMN name, DROP COLUMN email, DROP COLUMN studio_name, DROP COLUMN place_day,
                    DROP COLUMN offer_expires_at, DROP COLUMN offer_token_hash, DROP COLUMN tenant_id,
                    ALTER COLUMN family_member_id SET NOT NULL,
                    ALTER COLUMN payer_user_id SET NOT NULL,
                    ADD CONSTRAINT waitlist_entries_offer_is_held CHECK (
                        state != 'offered' OR num_nonnulls(hold_id, workflow_run_id, offered_at) = 3)
            $f$, s);
        END IF;

        IF to_regclass(format('%I.notifications', s)) IS NOT NULL THEN
            EXECUTE format('SELECT count(*) FROM %I.notifications WHERE user_id IS NULL', s) INTO n;
            IF n > 0 THEN
                RAISE EXCEPTION 'cannot revert signup-daily-limit: schema % has notifications with no user', s;
            END IF;
            EXECUTE format($f$
                ALTER TABLE %I.notifications
                    DROP CONSTRAINT notifications_one_recipient,
                    DROP COLUMN to_email, DROP COLUMN to_name,
                    ALTER COLUMN user_id SET NOT NULL
            $f$, s);
        END IF;
    END LOOP;
END $$;

UPDATE registry.resources SET limits = '[]' WHERE id = md5('metering-events/new-studio-signup')::uuid;

COMMIT;
