-- ABOUTME: Checks the signup-limit platform_settings row exists.
-- ABOUTME: Divides by zero, failing the verify, unless it is present.
-- Verify registry:signup-limit-settings on pg

BEGIN;
SET search_path TO registry, public;

SELECT 1/count(*) FROM platform_settings
 WHERE key = 'signups_per_ip_per_day';

ROLLBACK;
