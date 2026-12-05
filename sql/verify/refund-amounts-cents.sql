-- ABOUTME: Superseded verify for refund-amounts-cents.
-- ABOUTME: Everything it checked is dropped by drop-old-after-school-tables.

-- Verify registry:refund-amounts-cents on pg

BEGIN;

-- Every verify runs again against the final schema
-- (t/database/migration-verification.t), where the enrollments and drop_requests refund money no
-- longer exists. See drop-old-after-school-tables' verify.

ROLLBACK;
