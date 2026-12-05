-- ABOUTME: Superseded verify for attendance-tracking.
-- ABOUTME: Everything it checked is dropped by drop-old-after-school-tables.

-- Verify registry:attendance-tracking on pg

BEGIN;

-- Every verify runs again against the final schema
-- (t/database/migration-verification.t), where attendance_records no
-- longer exists. See drop-old-after-school-tables' verify.

ROLLBACK;
