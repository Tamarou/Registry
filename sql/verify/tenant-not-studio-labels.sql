-- ABOUTME: Verify no stored row in registry or any tenant schema still holds the previous studio default text.
-- ABOUTME: A tenant's own edit is not the default and passes; so does a schema without the workflow.

-- Verify registry:tenant-not-studio-labels on pg

BEGIN;

CREATE TEMPORARY TABLE tenant_not_studio_copy (wf text, step text, col text, old text) ON COMMIT DROP;
INSERT INTO tenant_not_studio_copy VALUES
    ('tenant-signup',      'profile', 'label',       'Your studio'),
    ('tenant-signup',      'review',  'description', 'Review and create your studio'),
    ('in-studio-day-view', NULL,      'description', 'One studio-local day''s occurrences, seats held and bookings');

DO $$
DECLARE
    s     name;
    c     record;
    stale boolean;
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
                EXECUTE format('SELECT EXISTS (SELECT 1 FROM %1$I.workflows WHERE slug = $1 AND %2$I = $2)', s, c.col)
                   INTO stale USING c.wf, c.old;
            ELSE
                EXECUTE format($f$
                    SELECT EXISTS (SELECT 1 FROM %1$I.workflow_steps st JOIN %1$I.workflows w ON w.id = st.workflow_id
                                    WHERE w.slug = $1 AND st.slug = $2 AND st.%2$I = $3)
                $f$, s, c.col) INTO stale USING c.wf, c.step, c.old;
            END IF;
            IF stale THEN
                RAISE EXCEPTION 'tenant-not-studio-labels: %.%/% % still says "%"', s, c.wf, coalesce(c.step, '-'), c.col, c.old;
            END IF;
        END LOOP;
    END LOOP;
END $$;

ROLLBACK;
