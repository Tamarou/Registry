-- ABOUTME: Superseded verify for pricing-plan-rate-check.
-- ABOUTME: Everything it checked is dropped by drop-old-after-school-tables.

-- Verify registry:pricing-plan-rate-check on pg

BEGIN;

-- Every verify runs again against the final schema
-- (t/database/migration-verification.t), where the pricing_plans rate check no
-- longer exists. See drop-old-after-school-tables' verify.

ROLLBACK;
