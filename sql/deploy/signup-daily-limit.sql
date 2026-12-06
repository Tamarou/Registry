-- ABOUTME: Ten new studio signups a day, counted by the New York date; waitlist entries and notifications for people with no account.
-- ABOUTME: In registry and every tenant schema; the limit itself is registry's, on its new studio signup resource.

-- Deploy registry:signup-daily-limit to pg
-- requires: offer-version-meters

BEGIN;

SET client_min_messages = 'warning';

UPDATE registry.resources
   SET limits = '[{"meter": "tenant_signups", "counts": "everyone", "period": {"kind": "day", "zone": "America/New_York"}, "units": 10, "when_full": "waitlist", "offer_hold_hours": 48}]'
 WHERE id = md5('metering-events/new-studio-signup')::uuid;

DO $$
DECLARE
    s name;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        IF to_regclass(format('%I.waitlist_entries', s)) IS NOT NULL THEN
            -- A signup entry is held by a person known only by name and email.
            EXECUTE format($f$
                ALTER TABLE %1$I.waitlist_entries
                    ALTER COLUMN family_member_id DROP NOT NULL,
                    ALTER COLUMN payer_user_id DROP NOT NULL,
                    ADD COLUMN name text,
                    ADD COLUMN email text,
                    ADD COLUMN studio_name text,
                    ADD COLUMN place_day date,
                    ADD COLUMN offer_expires_at timestamp with time zone,
                    ADD COLUMN offer_token_hash text UNIQUE,
                    ADD COLUMN tenant_id uuid REFERENCES %1$I.tenants (id)
            $f$, s);
            EXECUTE format($f$
                ALTER TABLE %1$I.waitlist_entries
                    ADD CONSTRAINT waitlist_entries_one_holder_kind CHECK (
                        (family_member_id IS NOT NULL AND payer_user_id IS NOT NULL
                            AND num_nonnulls(name, email, studio_name) = 0)
                        OR (family_member_id IS NULL AND payer_user_id IS NULL
                            AND num_nonnulls(name, email, studio_name) = 3)
                    )
            $f$, s);
            EXECUTE format('ALTER TABLE %I.waitlist_entries DROP CONSTRAINT waitlist_entries_offer_is_held', s);
            -- A child's offer is a seat held for a run; a signup's is the place itself.
            EXECUTE format($f$
                ALTER TABLE %1$I.waitlist_entries
                    ADD CONSTRAINT waitlist_entries_offer_is_held CHECK (
                        state != 'offered'
                        OR (family_member_id IS NOT NULL AND num_nonnulls(hold_id, workflow_run_id, offered_at) = 3)
                        OR (family_member_id IS NULL
                            AND num_nonnulls(offered_at, place_day, offer_expires_at, offer_token_hash) = 4)
                    )
            $f$, s);
            -- A person is in a studio-signup line at most once. Default index name, as the others.
            EXECUTE format($f$
                CREATE UNIQUE INDEX ON %I.waitlist_entries (resource_id, lower(email))
                    WHERE state IN ('waiting', 'offered') AND email IS NOT NULL
            $f$, s);
            EXECUTE format('CREATE INDEX ON %I.waitlist_entries (tenant_id)', s);
        END IF;

        IF to_regclass(format('%I.notifications', s)) IS NOT NULL THEN
            EXECUTE format($f$
                ALTER TABLE %I.notifications
                    ALTER COLUMN user_id DROP NOT NULL,
                    ADD COLUMN to_email text,
                    ADD COLUMN to_name text,
                    ADD CONSTRAINT notifications_one_recipient CHECK (num_nonnulls(user_id, to_email) = 1)
            $f$, s);
        END IF;
    END LOOP;
END $$;

COMMIT;
