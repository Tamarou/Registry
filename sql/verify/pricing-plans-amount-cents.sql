-- ABOUTME: Superseded verify for pricing-plans-amount-cents.
-- ABOUTME: Everything it checked is dropped by drop-old-after-school-tables.

-- Verify registry:pricing-plans-amount-cents on pg

BEGIN;

-- Every verify runs again against the final schema
-- (t/database/migration-verification.t), where pricing_plans money no
-- longer exists. See drop-old-after-school-tables' verify.

ROLLBACK;
