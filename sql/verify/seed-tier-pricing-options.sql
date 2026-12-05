-- ABOUTME: Superseded verify for seed-tier-pricing-options.
-- ABOUTME: What it checked in pricing_plans is dropped by drop-old-after-school-tables; the archive table public.retired_platform_plans stays.

-- Verify registry:seed-tier-pricing-options on pg

BEGIN;

-- Every verify runs again against the final schema
-- (t/database/migration-verification.t), where the seeded tier rows in pricing_plans no
-- longer exists. See drop-old-after-school-tables' verify.

-- The rows a later change archived outlive pricing_plans. Sqitch verifies this
-- change right after deploying it, before that later change has made the table.
DO $$
BEGIN
    IF to_regclass('public.retired_platform_plans') IS NOT NULL THEN
        EXECUTE 'SELECT id, metadata FROM public.retired_platform_plans WHERE FALSE';
    END IF;
END $$;

ROLLBACK;
