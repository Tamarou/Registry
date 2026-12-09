-- ABOUTME: The platform-term overlap trigger's function carries a comment stating its READ COMMITTED assumption.
-- ABOUTME: A COMMENT, because the function's deploy script is already deployed and is not edited.

-- Deploy registry:platform-term-trigger-isolation-note to pg
-- requires: clone-schema-keeps-triggers

BEGIN;

SET client_min_messages = 'warning';

COMMENT ON FUNCTION registry.entitlement_one_platform_term() IS
    'Refuses a second active platform entitlement to payment processing over the same period. '
    'Race-safe only under READ COMMITTED: the per-holder advisory lock makes concurrent grants take turns, '
    'and the overlap check then needs a fresh snapshot to see the first grant. A REPEATABLE READ or '
    'SERIALIZABLE caller keeps the snapshot taken before the lock and can miss it; grant in a READ COMMITTED transaction.';

COMMIT;
