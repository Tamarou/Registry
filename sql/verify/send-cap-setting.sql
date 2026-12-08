-- Verify registry:send-cap-setting on pg
-- (solo-v5-metering deletes the row, so the table is what this checks)

BEGIN;
SET search_path TO registry, public;

SELECT 1/count(*) FROM information_schema.tables
 WHERE table_schema = 'registry' AND table_name = 'platform_settings';

ROLLBACK;
