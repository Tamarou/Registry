-- ABOUTME: Superseded verify for drop-transfer-business-rules.
-- ABOUTME: Everything it checked is dropped by drop-old-after-school-tables.

-- Verify registry:drop-transfer-business-rules on pg

BEGIN;

-- Every verify runs again against the final schema
-- (t/database/migration-verification.t), where the enrollment drop and transfer columns and the drop_requests and transfer_requests tables no
-- longer exists. See drop-old-after-school-tables' verify.

ROLLBACK;
