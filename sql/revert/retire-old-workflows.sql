-- ABOUTME: Reverts retire-old-workflows: removes Solo v4 so v3 is current again. The deleted workflow rows are not restored.
-- ABOUTME: Refuses while anyone holds v4: a moved holder's ended v3 entitlement cannot be reopened.

-- Revert registry:retire-old-workflows from pg

BEGIN;

SET client_min_messages = 'warning';

DO $$
DECLARE
    holders text;
BEGIN
    SELECT string_agg(DISTINCT coalesce(t.slug, coalesce(e.holder_user_id, e.holder_family_member_id)::text), ', ')
      INTO holders
      FROM registry.entitlements e LEFT JOIN registry.tenants t ON t.id = e.holder_tenant_id
     WHERE e.offer_version_id = md5('retire-old-workflows/version')::uuid;
    IF holders IS NOT NULL THEN
        RAISE EXCEPTION 'cannot revert retire-old-workflows: tenants [%] hold Solo v4', holders;
    END IF;
END $$;

-- Published versions are append-only and superseding happens once; this
-- change's own rows are the exception, undone while the guard is lifted.
-- The stored workflows deleted by the deploy come back only by re-importing
-- their YAML from a checkout that still has it.
ALTER TABLE registry.offer_versions DISABLE TRIGGER offer_versions_immutable;
DELETE FROM registry.offer_versions WHERE id = md5('retire-old-workflows/version')::uuid;
UPDATE registry.offer_versions SET superseded_at = NULL WHERE id = md5('solo-grants-session-workflows/version')::uuid;
ALTER TABLE registry.offer_versions ENABLE TRIGGER offer_versions_immutable;

COMMIT;
