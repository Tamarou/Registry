-- ABOUTME: Superseded verify for retire-unpublished-platform-plans.
-- ABOUTME: Everything it checked is dropped by drop-old-after-school-tables.

-- Verify registry:retire-unpublished-platform-plans on pg

BEGIN;

-- Every verify runs again against the final schema
-- (t/database/migration-verification.t), where the retired plan rows in pricing_plans no
-- longer exists. See drop-old-after-school-tables' verify.

ROLLBACK;
