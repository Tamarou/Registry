-- ABOUTME: Superseded verify for seed-free-platform-plan.
-- ABOUTME: Everything it checked is dropped by drop-old-after-school-tables.

-- Verify registry:seed-free-platform-plan on pg

BEGIN;

-- Every verify runs again against the final schema
-- (t/database/migration-verification.t), where the Free plan row in pricing_plans no
-- longer exists. See drop-old-after-school-tables' verify.

ROLLBACK;
