-- Verify registry:payments on pg

BEGIN;

-- The money columns are deliberately absent: a later change renames them, so
-- asserting them here would fail once that change deploys.
SELECT id, user_id, currency, status, stripe_payment_intent_id,
       stripe_payment_method_id, metadata, created_at, updated_at,
       completed_at, error_message
FROM registry.payments
WHERE FALSE;

-- payment_items, which this change also created, is dropped by
-- drop-old-after-school-tables; every verify runs against the final schema.

ROLLBACK;