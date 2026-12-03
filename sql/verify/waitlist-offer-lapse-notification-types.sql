-- Verify registry:waitlist-offer-lapse-notification-types on pg

BEGIN;
SET search_path TO registry, public;

SELECT 1/COUNT(*)
FROM pg_enum e
JOIN pg_type t ON t.oid = e.enumtypid
WHERE t.typname = 'notification_type'
  AND e.enumlabel IN ('waitlist_offered', 'waitlist_lapsed')
HAVING COUNT(*) = 2;

ROLLBACK;
