-- ABOUTME: Verify Solo v6 is published (a later Solo version may supersede it) without the retired workflows' run rights, with v5 superseded.
-- ABOUTME: Also fails while any retired workflow row remains in registry or a tenant schema.

-- Verify registry:retire-stale-workflows on pg

BEGIN;

DO $$
DECLARE
    s name;
    left_over bigint;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM registry.offer_versions
                    WHERE id = md5('retire-stale-workflows/version')::uuid AND published_at IS NOT NULL)
    OR NOT EXISTS (SELECT 1 FROM registry.offer_versions
                    WHERE id = md5('solo-v5-metering/version')::uuid AND superseded_at IS NOT NULL)
    OR EXISTS (SELECT 1 FROM registry.offer_version_resources s JOIN registry.resources r ON r.id = s.resource_id
                WHERE s.offer_version_id = md5('retire-stale-workflows/version')::uuid
                  AND r.name IN ('run:__default__', 'run:event-creation', 'run:location-creation',
                                 'run:outcome-definition-creation', 'run:program-creation-enhanced',
                                 'run:project-creation', 'run:workflow-step-creation'))
    THEN
        RAISE EXCEPTION 'Solo v6 is not published without the retired workflows'' run rights, or Solo v5 is not superseded';
    END IF;

    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.workflows', s)) IS NULL;
        EXECUTE format($f$SELECT count(*) FROM %I.workflows
                           WHERE authored_by = 'registry' AND slug IN ('__default__', 'event-creation', 'location-creation',
                                          'outcome-definition-creation', 'program-creation-enhanced',
                                          'project-creation', 'workflow-step-creation')$f$, s) INTO left_over;
        IF left_over > 0 THEN
            RAISE EXCEPTION 'schema % still holds % retired workflow(s)', s, left_over;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
