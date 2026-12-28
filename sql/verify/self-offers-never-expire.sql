-- ABOUTME: Verify no schema has a published offer to itself without an expiry policy, and that its versions are immutable again.
-- ABOUTME: A failure here stops the deploy (sqitch.conf sets deploy.verify).

-- Verify registry:self-offers-never-expire on pg

BEGIN;

DO $$
DECLARE
    s   name;
    bad text;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.offer_versions', s)) IS NULL;
        EXECUTE format($f$
            SELECT string_agg(id::text, ', ' ORDER BY id) FROM %I.offer_versions
             WHERE published_at IS NOT NULL
               AND conditions @> '[{"kind": "holder_is_offerer"}]'
               AND coalesce(policies->'expiry'->>'kind', '') = ''
        $f$, s) INTO bad;
        IF bad IS NOT NULL THEN
            RAISE EXCEPTION '% has offers to itself with no expiry policy: %', s, bad;
        END IF;
        IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = to_regclass(format('%I.offer_versions', s))
                                                  AND tgname = 'offer_versions_immutable' AND tgenabled = 'O') THEN
            RAISE EXCEPTION '%.offer_versions is not immutable: its trigger is missing or disabled', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
