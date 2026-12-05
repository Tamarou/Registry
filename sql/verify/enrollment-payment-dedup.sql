-- ABOUTME: Superseded verify for enrollment-payment-dedup.
-- ABOUTME: Everything it checked is dropped by drop-old-after-school-tables.

-- Verify registry:enrollment-payment-dedup on pg

BEGIN;

-- Every verify runs again against the final schema
-- (t/database/migration-verification.t), where the enrollments payment index no
-- longer exists. See drop-old-after-school-tables' verify.

ROLLBACK;
