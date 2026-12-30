-- ABOUTME: Drops offers.removed_at, and so the record of which offers were removed, from registry and every tenant schema,
-- ABOUTME: including tenants clone_schema provisioned since deploy. It takes its locks as the deploy does.

-- Revert registry:offers-removed-at from pg

BEGIN;

SET client_min_messages = 'warning';

-- Sqitch reverts by itself when verify fails, which is while the site is in use. The deploy says why this lets go.
DO $$
DECLARE
    give_up constant timestamptz := clock_timestamp() + interval '5 minutes';
    s       name;
BEGIN
    LOOP
        BEGIN
            -- A signup that is still open has cloned the column, and the loop below would not see its tenant.
            LOCK TABLE registry.tenants IN SHARE ROW EXCLUSIVE MODE;

            SET LOCAL lock_timeout = '100ms';
            FOR s IN
                SELECT 'registry'::name
                UNION ALL
                SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
            LOOP
                CONTINUE WHEN to_regclass(format('%I.offers', s)) IS NULL;
                EXECUTE format('ALTER TABLE %I.offers DROP COLUMN IF EXISTS removed_at', s);
            END LOOP;
            EXIT;
        EXCEPTION WHEN lock_not_available THEN
            IF clock_timestamp() > give_up THEN
                RAISE EXCEPTION 'offers-removed-at: the offers of % were in use at every try for 5 minutes. Nothing was changed. Revert again when the transaction that holds them has ended', coalesce(s, 'registry');
            END IF;
            PERFORM pg_sleep(0.2);
        END;
    END LOOP;
END $$;

COMMIT;
