-- ABOUTME: Restores the studio wording on stored rows that hold the tenant default, in registry and every tenant schema.
-- ABOUTME: A row holding other text (a tenant's own edit) is left as it is.

-- Revert registry:tenant-not-studio-labels from pg

BEGIN;

SET client_min_messages = 'warning';

CREATE TEMPORARY TABLE tenant_not_studio_copy (wf text, step text, col text, old text, new text) ON COMMIT DROP;
INSERT INTO tenant_not_studio_copy VALUES
    ('tenant-signup',      'profile', 'label',       'Your studio',                                                    'Your tenant'),
    ('tenant-signup',      'review',  'description', 'Review and create your studio',                                  'Review and create your tenant'),
    ('in-studio-day-view', NULL,      'description', 'One studio-local day''s occurrences, seats held and bookings',   'One local day''s occurrences, seats held and bookings');

DO $$
DECLARE
    s name;
    c record;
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
                  USING c.wf, c.old, c.new;
            ELSE
                EXECUTE format($f$
                    UPDATE %1$I.workflow_steps st SET %2$I = $3
                      FROM %1$I.workflows w
                     WHERE w.id = st.workflow_id AND w.slug = $1 AND st.slug = $2 AND st.%2$I = $4
                $f$, s, c.col) USING c.wf, c.step, c.old, c.new;
            END IF;
        END LOOP;
    END LOOP;
END $$;

COMMIT;
