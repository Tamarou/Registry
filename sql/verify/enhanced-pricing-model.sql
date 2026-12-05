-- ABOUTME: Superseded verify for enhanced-pricing-model.
-- ABOUTME: Everything it checked is dropped by drop-old-after-school-tables.

-- Verify registry:enhanced-pricing-model on pg

BEGIN;

-- Every verify runs again against the final schema
-- (t/database/migration-verification.t), where pricing_plans no
-- longer exists. See drop-old-after-school-tables' verify.

ROLLBACK;
