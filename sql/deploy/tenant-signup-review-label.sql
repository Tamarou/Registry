-- ABOUTME: Renames the stored tenant-signup review step's label from "Review and pay" to "Review and create".
-- ABOUTME: Signup takes no card, so nothing is paid on that page; from_yaml will not update a stored workflow.

-- Deploy registry:tenant-signup-review-label to pg
-- requires: connector-tool-calls-meter

BEGIN;

SET client_min_messages = 'warning';
SET search_path TO registry, public;

UPDATE workflow_steps s
   SET label = 'Review and create'
  FROM workflows w
 WHERE w.id = s.workflow_id AND w.slug = 'tenant-signup' AND s.slug = 'review';

COMMIT;
