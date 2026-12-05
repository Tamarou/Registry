-- ABOUTME: Superseded verify for remove-free-platform-plan.
-- ABOUTME: What it checked in pricing_plans is dropped by drop-old-after-school-tables; the archive table public.removed_free_platform_plan stays.

-- Verify registry:remove-free-platform-plan on pg

BEGIN;

-- Every verify runs again against the final schema
-- (t/database/migration-verification.t), where the platform plan rows in pricing_plans no
-- longer exists. See drop-old-after-school-tables' verify.

-- The rows it archived outlive pricing_plans.
SELECT id FROM public.removed_free_platform_plan WHERE FALSE;

ROLLBACK;
