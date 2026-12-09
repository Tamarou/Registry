-- ABOUTME: Drops the pending_refunds GIN index from registry and every tenant schema.
-- ABOUTME: Lookups of a held refund fall back to scanning payments.

-- Revert registry:payments-pending-refunds-index from pg

BEGIN;

SET client_min_messages = 'warning';

-- By definition, not name: clone_schema's copy of an expression index is named
-- payments_expr_idx, so tenants provisioned since carry it under that name.
DO
$$
DECLARE
    i record;
BEGIN
    FOR i IN SELECT schemaname, indexname FROM pg_indexes
              WHERE tablename = 'payments' AND indexdef LIKE '%USING gin (%pending_refunds%' LOOP
        EXECUTE format('DROP INDEX %I.%I', i.schemaname, i.indexname);
    END LOOP;
END;
$$ LANGUAGE plpgsql;

COMMIT;
