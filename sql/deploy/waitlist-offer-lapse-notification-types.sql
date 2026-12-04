-- Deploy registry:waitlist-offer-lapse-notification-types to pg
-- requires: entitlement-change-adds-approval
--
-- The queue's offer and its lapse are their own message types, apart from the old
-- model's waitlist_offer and waitlist_expiration, which the retiring sweeps still send.
--
-- ALTER TYPE ... ADD VALUE cannot run inside a transaction.

SET client_min_messages = 'warning';
SET search_path TO registry, public;

ALTER TYPE notification_type ADD VALUE IF NOT EXISTS 'waitlist_offered';
ALTER TYPE notification_type ADD VALUE IF NOT EXISTS 'waitlist_lapsed';
