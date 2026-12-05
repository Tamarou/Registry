-- ABOUTME: Superseded verify for add-payment-to-enrollments.
-- ABOUTME: Everything it checked is dropped by drop-old-after-school-tables.

-- Verify registry:add-payment-to-enrollments on pg

BEGIN;

-- Every verify runs again against the final schema
-- (t/database/migration-verification.t), where enrollments.payment_id no
-- longer exists. See drop-old-after-school-tables' verify.

ROLLBACK;
