-- ABOUTME: Restores the stored tenant-signup review step's old "Review and pay" label.
-- ABOUTME: Pairs with the deploy script that renamed it.

-- Revert registry:tenant-signup-review-label from pg

BEGIN;

SET client_min_messages = 'warning';
SET search_path TO registry, public;

UPDATE workflow_steps s
   SET label = 'Review and pay'
  FROM workflows w
 WHERE w.id = s.workflow_id AND w.slug = 'tenant-signup' AND s.slug = 'review';

COMMIT;
