-- ABOUTME: Superseded verify for set-launch-revenue-share-rate.
-- ABOUTME: What it checked in pricing_plans is dropped by drop-old-after-school-tables; the archive table public.launch_rate_marker_metadata stays.

-- Verify registry:set-launch-revenue-share-rate on pg

BEGIN;

-- Every verify runs again against the final schema
-- (t/database/migration-verification.t), where the launch plan in pricing_plans no
-- longer exists. See drop-old-after-school-tables' verify.

-- The rows a later change archived outlive pricing_plans. Sqitch verifies this
-- change right after deploying it, before that later change has made the table.
DO $$
BEGIN
    IF to_regclass('public.launch_rate_marker_metadata') IS NOT NULL THEN
        EXECUTE 'SELECT id, metadata FROM public.launch_rate_marker_metadata WHERE FALSE';
    END IF;
END $$;

ROLLBACK;
