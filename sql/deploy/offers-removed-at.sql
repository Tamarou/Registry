-- ABOUTME: offers.removed_at says when an offer was removed, in registry and every tenant schema. An offer that was not has none.
-- ABOUTME: Taken together or not at all: the deploy lets go of every table as soon as one of them is in use, and tries again.

-- Deploy registry:offers-removed-at to pg
-- requires: workflow-plain-words

BEGIN;

SET client_min_messages = 'warning';

-- The column needs each table of offers for itself, and the release still serving reads them all the time: signup the
-- platform's, a booking those of its tenant and the platform's. No order of locks suits both. A signup may have read
-- registry's before it asks for registry.tenants, and copies registry's after that; a booking that has read its
-- tenant's asks for registry's, which stand first here. So nobody is made to wait for a deploy that waits itself.
DO $$
DECLARE
    give_up constant timestamptz := clock_timestamp() + interval '5 minutes';
    s       name;
BEGIN
    LOOP
        BEGIN
            -- A signup that is still open has cloned a registry without this column, and the loop below would not see
            -- its tenant. This waits for it, with nothing else in hand, and holds the next until the column is there.
            LOCK TABLE registry.tenants IN SHARE ROW EXCLUSIVE MODE;

            -- Well below deadlock_timeout, so that this lets go before anybody who waits for it is stopped.
            SET LOCAL lock_timeout = '100ms';
            FOR s IN
                SELECT 'registry'::name
                UNION ALL
                SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
            LOOP
                CONTINUE WHEN to_regclass(format('%I.offers', s)) IS NULL;
                EXECUTE format('ALTER TABLE %I.offers ADD COLUMN removed_at timestamp with time zone', s);
            END LOOP;
            EXIT;
        EXCEPTION WHEN lock_not_available THEN
            -- Every lock and column of this try is gone.
            IF clock_timestamp() > give_up THEN
                RAISE EXCEPTION 'offers-removed-at: the offers of % were in use at every try for 5 minutes. Nothing was changed. Deploy again when the transaction that holds them has ended', coalesce(s, 'registry');
            END IF;
            PERFORM pg_sleep(0.2);
        END;
    END LOOP;
END $$;

COMMIT;
