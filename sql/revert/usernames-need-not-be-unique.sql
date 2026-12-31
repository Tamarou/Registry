-- ABOUTME: Puts the UNIQUE constraint of users.username back in registry and every tenant schema. It changes data first: in each
-- ABOUTME: schema the oldest account keeps a username that several have, and the others get a number after it, for good.

-- Revert registry:usernames-need-not-be-unique from pg

BEGIN;

SET client_min_messages = 'warning';

-- Sqitch reverts by itself when verify fails, which is while the site is in use. The deploy says why this lets go.
DO $$
DECLARE
    give_up constant timestamptz := clock_timestamp() + interval '5 minutes';
    s       name;
    renamed bigint;
BEGIN
    LOOP
        BEGIN
            -- A signup that is still open has cloned a registry without the constraint, and the loop below would not see its tenant.
            LOCK TABLE registry.tenants IN SHARE ROW EXCLUSIVE MODE;

            SET LOCAL lock_timeout = '100ms';
            FOR s IN
                SELECT 'registry'::name
                UNION ALL
                SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
            LOOP
                CONTINUE WHEN to_regclass(format('%I.users', s)) IS NULL;
                -- Verify may have failed because one still has it.
                CONTINUE WHEN EXISTS (
                    SELECT 1 FROM pg_constraint k JOIN pg_attribute a ON a.attrelid = k.conrelid AND a.attname = 'username'
                     WHERE k.conrelid = to_regclass(format('%I.users', s)) AND k.contype = 'u' AND k.conkey = ARRAY[a.attnum]);

                EXECUTE format('LOCK TABLE %I.users IN ACCESS EXCLUSIVE MODE', s);
                -- A username with its number may be somebody's too, so until none is there twice. It ends: a number
                -- makes a username longer, so each round settles at least the shortest ones.
                LOOP
                    EXECUTE format($sql$
                        UPDATE %1$I.users u SET username = u.username || d.n
                          FROM (SELECT id, row_number() OVER (PARTITION BY username ORDER BY created_at, id) AS n FROM %1$I.users) d
                         WHERE d.id = u.id AND d.n > 1$sql$, s);
                    GET DIAGNOSTICS renamed = ROW_COUNT;    -- EXECUTE does not set FOUND
                    EXIT WHEN renamed = 0;
                END LOOP;
                EXECUTE format('ALTER TABLE %I.users ADD UNIQUE (username)', s);
            END LOOP;
            EXIT;
        EXCEPTION WHEN lock_not_available THEN
            IF clock_timestamp() > give_up THEN
                RAISE EXCEPTION 'usernames-need-not-be-unique: the users of % were in use at every try for 5 minutes. Nothing was changed. Revert again when the transaction that holds them has ended', coalesce(s, 'registry');
            END IF;
            PERFORM pg_sleep(0.2);
        END;
    END LOOP;
END $$;

COMMIT;
