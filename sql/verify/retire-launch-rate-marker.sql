-- ABOUTME: Superseded verify for retire-launch-rate-marker.
-- ABOUTME: Everything it checked is dropped by drop-old-after-school-tables.

-- Verify registry:retire-launch-rate-marker on pg

BEGIN;

-- Every verify runs again against the final schema
-- (t/database/migration-verification.t), where the launch marker on pricing_plans no
-- longer exists. See drop-old-after-school-tables' verify.

ROLLBACK;
