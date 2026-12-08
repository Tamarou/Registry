-- ABOUTME: Removes the signup-limit platform_settings row.
-- ABOUTME: Signup then falls back to the code defaults, as if they had never been set.
-- Revert registry:signup-limit-settings from pg

BEGIN;

SET client_min_messages = 'warning';
SET search_path TO registry, public;

DELETE FROM platform_settings WHERE key = 'signups_per_ip_per_day';

COMMIT;
