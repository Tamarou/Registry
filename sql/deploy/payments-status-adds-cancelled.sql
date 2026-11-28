-- ABOUTME: A payment can be cancelled: an instalment row nothing will bill, once its Stripe schedule is cancelled.
-- ABOUTME: In registry and every tenant schema; tenants cloned after copy registry's CHECK.

-- Deploy registry:payments-status-adds-cancelled to pg
-- requires: offer-publishing-asks-approval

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
        EXECUTE format($f$
            ALTER TABLE %1$I.payments
                DROP CONSTRAINT payments_status_check,
                ADD CONSTRAINT payments_status_check
                    CHECK (status IN ('pending', 'processing', 'completed', 'failed',
                                      'refund_pending', 'refunded', 'partially_refunded', 'cancelled'))
        $f$, s);
    END LOOP;
END $$;

COMMIT;
