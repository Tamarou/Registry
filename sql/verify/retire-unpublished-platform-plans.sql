-- ABOUTME: Superseded verify for retire-unpublished-platform-plans.
-- ABOUTME: What it checked in pricing_plans is dropped by drop-old-after-school-tables; the archive table public.retired_platform_plans stays.

-- Verify registry:retire-unpublished-platform-plans on pg

BEGIN;

-- Every verify runs again against the final schema
-- (t/database/migration-verification.t), where the retired plan rows in pricing_plans no
-- longer exists. See drop-old-after-school-tables' verify.

-- The rows it archived outlive pricing_plans.
SELECT id FROM public.retired_platform_plans WHERE FALSE;

ROLLBACK;
