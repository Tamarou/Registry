-- ABOUTME: Superseded verify for flexible-enrollment-architecture.
-- ABOUTME: Everything it checked is dropped by drop-old-after-school-tables.

-- Verify registry:flexible-enrollment-architecture on pg

BEGIN;

-- Every verify runs again against the final schema
-- (t/database/migration-verification.t), where the enrollments student_type rule no
-- longer exists. See drop-old-after-school-tables' verify.

ROLLBACK;
