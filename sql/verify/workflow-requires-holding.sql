-- ABOUTME: Verify every schema's workflows has requires_holding, each platform-fee-refund-exception row requires 'operator',
-- ABOUTME: and copy_workflow copies both requires_holding and authored_by.

-- Verify registry:workflow-requires-holding on pg

BEGIN;

DO $$
DECLARE
    s name;
    def text;
    missing integer;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.workflows', s)) IS NULL;
        EXECUTE format($sql$SELECT count(*) FROM %I.workflows
                            WHERE slug = 'platform-fee-refund-exception'
                              AND requires_holding IS DISTINCT FROM 'operator'$sql$, s) INTO missing;
        IF missing > 0 THEN
            RAISE EXCEPTION '%.workflows: platform-fee-refund-exception does not require operator', s;
        END IF;
    END LOOP;

    def := pg_get_functiondef('registry.copy_workflow(text, uuid, text)'::regprocedure);
    IF def NOT LIKE '%roles, public, authored_by%' THEN
        RAISE EXCEPTION 'registry.copy_workflow does not copy authored_by';
    END IF;
    IF def NOT LIKE '%roles, public, authored_by, requires_holding%' THEN
        RAISE EXCEPTION 'registry.copy_workflow does not copy requires_holding';
    END IF;
END $$;

ROLLBACK;
