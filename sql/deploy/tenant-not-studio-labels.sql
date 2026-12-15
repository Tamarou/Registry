-- ABOUTME: Stored copy that still calls the customer organisation a studio says tenant, in registry and every tenant schema.
-- ABOUTME: A row is changed only while it holds the previous default text; a tenant's own edit is kept and named in a NOTICE.

-- Deploy registry:tenant-not-studio-labels to pg
-- requires: tenant-brands

BEGIN;

-- No client_min_messages = warning here: the NOTICE naming each kept edit is
-- the deploy's report of what it skipped.

-- `workflow import` leaves an existing workflow alone, so the YAML's new text
-- reaches no stored row. Each change names its workflow, its step (null for
-- the workflow's own row), the column, and the old and new default text.
CREATE TEMPORARY TABLE tenant_not_studio_copy (wf text, step text, col text, old text, new text) ON COMMIT DROP;
INSERT INTO tenant_not_studio_copy VALUES
    ('tenant-signup',      'profile', 'label',       'Your studio',                                                    'Your tenant'),
    ('tenant-signup',      'review',  'description', 'Review and create your studio',                                  'Review and create your tenant'),
    ('in-studio-day-view', NULL,      'description', 'One studio-local day''s occurrences, seats held and bookings',   'One local day''s occurrences, seats held and bookings');

DO $$
DECLARE
    s    name;
    c    record;
    kept record;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.workflows', s)) IS NULL
                   OR to_regclass(format('%I.workflow_steps', s)) IS NULL;
        FOR c IN SELECT * FROM tenant_not_studio_copy LOOP
            IF c.step IS NULL THEN
                EXECUTE format('UPDATE %1$I.workflows SET %2$I = $2 WHERE slug = $1 AND %2$I = $3', s, c.col)
                  USING c.wf, c.new, c.old;
                FOR kept IN EXECUTE format('SELECT %2$I AS text FROM %1$I.workflows WHERE slug = $1 AND %2$I IS NOT NULL AND %2$I <> $2', s, c.col)
                  USING c.wf, c.new
                LOOP
                    RAISE NOTICE 'tenant-not-studio-labels: kept %.% % (%), edited from the default', s, c.wf, c.col, kept.text;
                END LOOP;
            ELSE
                EXECUTE format($f$
                    UPDATE %1$I.workflow_steps st SET %2$I = $3
                      FROM %1$I.workflows w
                     WHERE w.id = st.workflow_id AND w.slug = $1 AND st.slug = $2 AND st.%2$I = $4
                $f$, s, c.col) USING c.wf, c.step, c.new, c.old;
                FOR kept IN EXECUTE format($f$
                    SELECT st.%2$I AS text FROM %1$I.workflow_steps st JOIN %1$I.workflows w ON w.id = st.workflow_id
                     WHERE w.slug = $1 AND st.slug = $2 AND st.%2$I IS NOT NULL AND st.%2$I <> $3
                $f$, s, c.col) USING c.wf, c.step, c.new
                LOOP
                    RAISE NOTICE 'tenant-not-studio-labels: kept %.%/% % (%), edited from the default', s, c.wf, c.step, c.col, kept.text;
                END LOOP;
            END IF;
        END LOOP;
    END LOOP;
END $$;

COMMIT;
