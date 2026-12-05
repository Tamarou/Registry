-- ABOUTME: Superseded verify for fix-multi-child-enrollments.
-- ABOUTME: Everything it checked is dropped by drop-old-after-school-tables.

-- Verify registry:fix-multi-child-enrollments on pg

BEGIN;

-- Every verify runs again against the final schema
-- (t/database/migration-verification.t), where the enrollments uniqueness rule and parent_id no
-- longer exists. See drop-old-after-school-tables' verify.

ROLLBACK;
