-- ABOUTME: Superseded verify for seed-tier-pricing-options.
-- ABOUTME: Everything it checked is dropped by drop-old-after-school-tables.

-- Verify registry:seed-tier-pricing-options on pg

BEGIN;

-- Every verify runs again against the final schema
-- (t/database/migration-verification.t), where the seeded tier rows in pricing_plans no
-- longer exists. See drop-old-after-school-tables' verify.

ROLLBACK;
