-- ABOUTME: Superseded verify for fix-waitlist-family-member-refs.
-- ABOUTME: Everything it checked is dropped by drop-old-after-school-tables.

-- Verify registry:fix-waitlist-family-member-refs on pg

BEGIN;

-- Every verify runs again against the final schema
-- (t/database/migration-verification.t), where the waitlist table no
-- longer exists. See drop-old-after-school-tables' verify.

ROLLBACK;
