-- Verify registry:tenant-scoped-payments to pg

BEGIN;

SET client_min_messages = 'warning';
SET search_path TO registry, public;

-- For each tenant schema: verify the payments table exists. payment_items and
-- enrollments (whose payment_id FK this change also checked) are dropped by
-- drop-old-after-school-tables, and every verify runs against the final schema.
--
-- With zero tenants (fresh test DB) the loop is a no-op and the verify
-- trivially passes -- that is correct and expected.

DO
$$
DECLARE
    s              name;
BEGIN
    FOR s IN SELECT slug FROM registry.tenants LOOP
        CONTINUE WHEN to_regnamespace(quote_ident(s)) IS NULL;

        IF to_regclass(format('%I.payments', s)) IS NULL THEN
            RAISE EXCEPTION 'Tenant % is missing the payments table', s;
        END IF;
    END LOOP;

    -- Verify no registry.payments rows still belong to a provisioned tenant.
    -- A non-empty result means the migration applied partially (rows moved to the
    -- tenant schema but the registry originals were not deleted), or the migration
    -- was never applied and the verify is catching that.
    IF EXISTS (
        SELECT 1 FROM registry.payments p
        JOIN registry.tenants t ON t.slug = p.metadata->>'tenant_slug'
        WHERE to_regnamespace(quote_ident(t.slug)) IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'tenant-scoped-payments: registry.payments still holds rows belonging to a provisioned tenant';
    END IF;
END
$$ LANGUAGE plpgsql;

COMMIT;
