-- ABOUTME: Verify every schema's workflows carry authored_by (NOT NULL) and disabled_at, and copy_workflow copies authored_by.
-- ABOUTME: Checked per schema, because a tenant's workflows live in its own schema.

-- Verify registry:workflow-provenance on pg

BEGIN;

DO $$
DECLARE
    s name;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.workflows', s)) IS NULL;
        EXECUTE format('SELECT authored_by, disabled_at FROM %I.workflows WHERE false', s);
        IF NOT EXISTS (
            SELECT 1 FROM information_schema.columns
             WHERE table_schema = s AND table_name = 'workflows'
               AND column_name = 'authored_by' AND is_nullable = 'NO'
        ) THEN
            RAISE EXCEPTION '%.workflows.authored_by must be NOT NULL', s;
        END IF;
    END LOOP;

    IF pg_get_functiondef('registry.copy_workflow(text, uuid, text)'::regprocedure)
       NOT LIKE '%roles, public, authored_by%' THEN
        RAISE EXCEPTION 'registry.copy_workflow does not copy authored_by';
    END IF;
END $$;

ROLLBACK;
