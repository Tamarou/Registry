-- ABOUTME: Superseded verify for refund-application-fee-config.
-- ABOUTME: Everything it checked is dropped by drop-old-after-school-tables.

-- Verify registry:refund-application-fee-config on pg

BEGIN;

-- Every verify runs again against the final schema
-- (t/database/migration-verification.t), where the refund fee key on pricing_plans no
-- longer exists. See drop-old-after-school-tables' verify.

ROLLBACK;
