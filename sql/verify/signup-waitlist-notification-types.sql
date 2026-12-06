-- Verify registry:signup-waitlist-notification-types on pg

BEGIN;
SET search_path TO registry, public;

SELECT 1/(COUNT(*) = 3)::int
FROM pg_enum e
JOIN pg_type t ON t.oid = e.enumtypid
WHERE t.typname = 'notification_type'
  AND e.enumlabel IN ('signup_waitlist_joined', 'signup_place_offered', 'signup_place_lapsed');

ROLLBACK;
