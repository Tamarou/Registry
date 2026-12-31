-- ABOUTME: Two accounts may have the same username: drops the UNIQUE constraint of users.username in registry and every tenant schema.
-- ABOUTME: Taken together or not at all: the deploy lets go of every table as soon as one of them is in use, and tries again.

-- Deploy registry:usernames-need-not-be-unique to pg
-- requires: workflow-runs-starter-index

BEGIN;

SET client_min_messages = 'warning';

-- Each table of users is needed for itself, and the release still serving reads them with every request. No order of
-- locks suits a signup: the run it writes first may refer to registry's users, then it asks for registry.tenants, and
-- after that it writes and copies registry's users. So, as in offers-removed-at, nobody waits for a deploy that waits.
-- That release goes on asking whether a username is free and gives a number to one that is not, which does no harm.
DO $$
DECLARE
    give_up constant timestamptz := clock_timestamp() + interval '5 minutes';
    s       name;
    c       name;
BEGIN
    LOOP
        BEGIN
            -- A signup that is still open has cloned a registry with the constraint, and the loop below would not see
            -- its tenant. This waits for it, with nothing else in hand, and holds the next until the constraint is gone.
            LOCK TABLE registry.tenants IN SHARE ROW EXCLUSIVE MODE;

            -- Well below deadlock_timeout, so that this lets go before anybody who waits for it is stopped.
            SET LOCAL lock_timeout = '100ms';
            -- Found by what it is: a tenant's may have another name than registry's.
            FOR s, c IN
                SELECT t.slug, k.conname
                  FROM (SELECT 'registry' AS slug UNION SELECT slug FROM registry.tenants) t
                  JOIN pg_constraint k ON k.conrelid = to_regclass(format('%I.users', t.slug)) AND k.contype = 'u'
                  JOIN pg_attribute a ON a.attrelid = k.conrelid AND a.attname = 'username' AND k.conkey = ARRAY[a.attnum]
                 ORDER BY t.slug <> 'registry', t.slug
            LOOP
                EXECUTE format('ALTER TABLE %I.users DROP CONSTRAINT %I', s, c);
            END LOOP;
            EXIT;
        EXCEPTION WHEN lock_not_available THEN
            -- Every lock and change of this try is gone.
            IF clock_timestamp() > give_up THEN
                RAISE EXCEPTION 'usernames-need-not-be-unique: the users of % were in use at every try for 5 minutes. Nothing was changed. Deploy again when the transaction that holds them has ended', coalesce(s, 'registry');
            END IF;
            PERFORM pg_sleep(0.2);
        END;
    END LOOP;
END $$;

COMMIT;
