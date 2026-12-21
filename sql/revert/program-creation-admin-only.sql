-- ABOUTME: program-creation admits admin and staff again where it admits admin alone, in registry and every tenant schema.
-- ABOUTME: A copy edited to any other roles is left as it is.

-- Revert registry:program-creation-admin-only from pg

-- The limit: this widens every [admin] row, including a tenant copy that was
-- already [admin] before the deploy, giving that tenant's staff back a right
-- it had removed. The deploy recorded nothing of which rows it narrowed, and
-- left no trace on them (workflows.updated_at is not touched by an UPDATE),
-- so a narrowed row and a copy already [admin] are the same data. No later
-- change can recover the difference: it runs only after the deploy has erased
-- it. (A row's xmin names the transaction that wrote it, but it changes with
-- any later edit, does not survive a dump and restore, and nothing records
-- the deploy's transaction to compare it with.) Before reverting, list the
-- tenants whose program-creation was [admin] before the deploy and narrow
-- them again afterwards.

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
        CONTINUE WHEN to_regclass(format('%I.workflows', s)) IS NULL;
        EXECUTE format($f$
            UPDATE %1$I.workflows SET roles = ARRAY['admin','staff']
             WHERE slug = 'program-creation' AND roles = ARRAY['admin']
        $f$, s);
    END LOOP;
END $$;

COMMIT;
