-- ABOUTME: Reverts solo-v5-metering: removes Solo v5 so v4 is current again. The daily mail cap setting is not restored.
-- ABOUTME: Effectively one-way: it refuses once any tenant holds Solo v5, and the deploy moved every v4 holder to v5.

-- Revert registry:solo-v5-metering from pg
--
-- This is effectively one-way. The deploy moved every active Solo v4 holder
-- onto v5 and ended its v4 entitlement, which cannot be reopened, so the revert
-- refuses as soon as any tenant holds v5. It succeeds only on a database where
-- nobody has held v5 (a fresh deploy, a test). It does not restore the
-- unverified_tenant_daily_mail_cap settings row either.

BEGIN;

SET client_min_messages = 'warning';

DO $$
DECLARE
    holders text;
BEGIN
    SELECT string_agg(DISTINCT coalesce(t.slug, coalesce(e.holder_user_id, e.holder_family_member_id)::text), ', ')
      INTO holders
      FROM registry.entitlements e LEFT JOIN registry.tenants t ON t.id = e.holder_tenant_id
     WHERE e.offer_version_id = md5('solo-v5-metering/version')::uuid;
    IF holders IS NOT NULL THEN
        RAISE EXCEPTION 'cannot revert solo-v5-metering: tenants [%] hold Solo v5', holders;
    END IF;
END $$;

-- Published versions are append-only and superseding happens once; this
-- change's own rows are the exception, undone while the guard is lifted.
-- The meters and payment plans go with the version.
ALTER TABLE registry.offer_versions DISABLE TRIGGER offer_versions_immutable;
DELETE FROM registry.offer_versions WHERE id = md5('solo-v5-metering/version')::uuid;
UPDATE registry.offer_versions SET superseded_at = NULL WHERE id = md5('retire-old-workflows/version')::uuid;
ALTER TABLE registry.offer_versions ENABLE TRIGGER offer_versions_immutable;

COMMIT;
