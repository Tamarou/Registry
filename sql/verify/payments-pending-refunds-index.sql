-- ABOUTME: Verifies the pending_refunds GIN index exists on registry.payments.
-- ABOUTME: Tenant copies are made by the same change and by clone_schema.

-- Verify registry:payments-pending-refunds-index

SELECT 1/(COUNT(*))::int
  FROM pg_indexes
 WHERE schemaname = 'registry' AND tablename = 'payments'
   AND indexname = 'idx_payments_pending_refunds' AND indexdef ILIKE '%USING gin%';
