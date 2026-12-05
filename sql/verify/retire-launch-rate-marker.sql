-- ABOUTME: Superseded verify for retire-launch-rate-marker.
-- ABOUTME: What it checked in pricing_plans is dropped by drop-old-after-school-tables; the archive table public.launch_rate_marker_metadata stays.

-- Verify registry:retire-launch-rate-marker on pg

BEGIN;

-- Every verify runs again against the final schema
-- (t/database/migration-verification.t), where the launch marker on pricing_plans no
-- longer exists. See drop-old-after-school-tables' verify.

-- The rows it archived outlive pricing_plans.
SELECT id, metadata FROM public.launch_rate_marker_metadata WHERE FALSE;

ROLLBACK;
