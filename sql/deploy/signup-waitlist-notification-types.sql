-- Deploy registry:signup-waitlist-notification-types to pg
-- requires: signup-daily-limit
--
-- A person waiting for a studio signup place is told they joined, that a place is
-- theirs, and that it lapsed: three message types of their own.
--
-- ALTER TYPE ... ADD VALUE cannot run inside a transaction.

SET client_min_messages = 'warning';
SET search_path TO registry, public;

ALTER TYPE notification_type ADD VALUE IF NOT EXISTS 'signup_waitlist_joined';
ALTER TYPE notification_type ADD VALUE IF NOT EXISTS 'signup_place_offered';
ALTER TYPE notification_type ADD VALUE IF NOT EXISTS 'signup_place_lapsed';
