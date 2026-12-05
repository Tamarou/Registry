-- ABOUTME: Superseded verify for waitlist-management.
-- ABOUTME: Everything it checked is dropped by drop-old-after-school-tables.

-- Verify registry:waitlist-management on pg

BEGIN;

-- Every verify runs again against the final schema
-- (t/database/migration-verification.t), where the waitlist table and its functions no
-- longer exists. See drop-old-after-school-tables' verify.

ROLLBACK;
