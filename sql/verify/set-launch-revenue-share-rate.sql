-- ABOUTME: Superseded verify for set-launch-revenue-share-rate.
-- ABOUTME: Everything it checked is dropped by drop-old-after-school-tables.

-- Verify registry:set-launch-revenue-share-rate on pg

BEGIN;

-- Every verify runs again against the final schema
-- (t/database/migration-verification.t), where the launch plan in pricing_plans no
-- longer exists. See drop-old-after-school-tables' verify.

ROLLBACK;
