-- ABOUTME: Verify Solo v4 is published (a later Solo version may supersede it) without the retired workflows' run rights, with v3 superseded.
-- ABOUTME: Also fails while any retired workflow row remains in registry or a tenant schema.

-- Verify registry:retire-old-workflows on pg

BEGIN;

DO $$
DECLARE
    s name;
    left_over bigint;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM registry.offer_versions
                    WHERE id = md5('retire-old-workflows/version')::uuid AND published_at IS NOT NULL)
    OR NOT EXISTS (SELECT 1 FROM registry.offer_versions
                    WHERE id = md5('solo-grants-session-workflows/version')::uuid AND superseded_at IS NOT NULL)
    OR EXISTS (SELECT 1 FROM registry.offer_version_resources s JOIN registry.resources r ON r.id = s.resource_id
                WHERE s.offer_version_id = md5('retire-old-workflows/version')::uuid
                  AND r.name IN ('run:admin-drop-approval', 'run:admin-transfer-approval', 'run:drop-request-processing',
                                 'run:parent-drop-request', 'run:parent-transfer-request', 'run:pricing-plan-creation',
                                 'run:session-creation', 'run:summer-camp-registration',
                                 'run:transfer-request-processing'))
    THEN
        RAISE EXCEPTION 'Solo v4 is not published without the retired workflows'' run rights, or Solo v3 is not superseded';
    END IF;

    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.workflows', s)) IS NULL;
        EXECUTE format($f$SELECT count(*) FROM %I.workflows
                           WHERE slug IN ('admin-drop-approval', 'admin-transfer-approval', 'drop-request-processing',
                                          'parent-drop-request', 'parent-transfer-request', 'pricing-plan-creation',
                                          'session-creation', 'summer-camp-registration',
                                          'transfer-request-processing')$f$, s) INTO left_over;
        IF left_over > 0 THEN
            RAISE EXCEPTION 'schema % still holds % retired workflow(s)', s, left_over;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
