-- ABOUTME: Back to a payment that is never cancelled: cancelled rows owe again, and the status CHECK loses 'cancelled'.
-- ABOUTME: In registry and every tenant schema.

-- Revert registry:payments-status-adds-cancelled from pg

BEGIN;

SET client_min_messages = 'warning';

DO $$
DECLARE
    s name;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.payments', s)) IS NULL;
        -- Only an instalment row is ever cancelled, and it was pending.
        EXECUTE format($f$UPDATE %I.payments SET status = 'pending' WHERE status = 'cancelled'$f$, s);
        EXECUTE format($f$
            ALTER TABLE %1$I.payments
                DROP CONSTRAINT payments_status_check,
                ADD CONSTRAINT payments_status_check
                    CHECK (status IN ('pending', 'processing', 'completed', 'failed',
                                      'refund_pending', 'refunded', 'partially_refunded'))
        $f$, s);
    END LOOP;
END $$;

COMMIT;
