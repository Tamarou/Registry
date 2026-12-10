-- ABOUTME: A GIN index on payments.metadata->'pending_refunds', so the refund a webhook names finds the payment holding it.
-- ABOUTME: In registry and every tenant schema; new tenants get it through clone_schema.

-- Deploy registry:payments-pending-refunds-index to pg
-- requires: workflow-builder-admin-only

BEGIN;

SET client_min_messages = 'warning';

-- Backs `(metadata->'pending_refunds') ? <refund id>`, the lookup refund.updated
-- makes on every delivery. The default jsonb_ops class is the one that serves `?`.
CREATE INDEX IF NOT EXISTS idx_payments_pending_refunds
    ON registry.payments USING gin ((metadata->'pending_refunds'));

DO
$$
DECLARE
    s name;
BEGIN
    FOR s IN SELECT slug FROM registry.tenants WHERE slug != 'registry' LOOP
        CONTINUE WHEN to_regclass(format('%I.payments', s)) IS NULL;

        EXECUTE format('CREATE INDEX IF NOT EXISTS idx_payments_pending_refunds
            ON %I.payments USING gin ((metadata->''pending_refunds''))', s);
    END LOOP;
END;
$$ LANGUAGE plpgsql;

COMMIT;
