-- ABOUTME: Reverts retire-stale-workflows: removes Solo v6 so v5 is current again. The deleted workflows are not restored.
-- ABOUTME: Effectively one-way: it refuses once any tenant holds Solo v6, and the deploy moved every v5 holder to v6.

-- Revert registry:retire-stale-workflows from pg
--
-- This is effectively one-way. The deploy moved every active Solo v5 holder
-- onto v6 and ended its v5 entitlement, which cannot be reopened, so the revert
-- refuses as soon as any tenant holds v6. It succeeds only on a database where
-- nobody has held v6 (a fresh deploy, a test). It never restores the deleted
-- workflows, templates, outcome definitions, or runs either.

BEGIN;

SET client_min_messages = 'warning';

DO $$
DECLARE
    holders text;
BEGIN
    SELECT string_agg(DISTINCT coalesce(t.slug, coalesce(e.holder_user_id, e.holder_family_member_id)::text), ', ')
      INTO holders
      FROM registry.entitlements e LEFT JOIN registry.tenants t ON t.id = e.holder_tenant_id
     WHERE e.offer_version_id = md5('retire-stale-workflows/version')::uuid;
    IF holders IS NOT NULL THEN
        RAISE EXCEPTION 'cannot revert retire-stale-workflows: tenants [%] hold Solo v6', holders;
    END IF;
END $$;

-- Published versions are append-only and superseding happens once; this
-- change's own rows are the exception, undone while the guard is lifted.
-- The meters and payment plans go with the version. The workflows deleted by
-- the deploy come back only by re-importing their YAML from a checkout that
-- still has it.
ALTER TABLE registry.offer_versions DISABLE TRIGGER offer_versions_immutable;
DELETE FROM registry.offer_versions WHERE id = md5('retire-stale-workflows/version')::uuid;
UPDATE registry.offer_versions SET superseded_at = NULL WHERE id = md5('solo-v5-metering/version')::uuid;
ALTER TABLE registry.offer_versions ENABLE TRIGGER offer_versions_immutable;

COMMIT;
