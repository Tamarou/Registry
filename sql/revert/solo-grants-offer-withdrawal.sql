-- ABOUTME: Revert solo-grants-offer-withdrawal: removes Solo v8, so v7 is current again.
-- ABOUTME: Refuses while anyone holds v8: a moved holder's ended v7 entitlement cannot be reopened.

-- Revert registry:solo-grants-offer-withdrawal from pg

BEGIN;

SET client_min_messages = 'warning';

DO $$
DECLARE
    holders text;
BEGIN
    SELECT string_agg(DISTINCT coalesce(t.slug, coalesce(e.holder_user_id, e.holder_family_member_id)::text), ', ')
      INTO holders
      FROM registry.entitlements e LEFT JOIN registry.tenants t ON t.id = e.holder_tenant_id
     WHERE e.offer_version_id = md5('solo-grants-offer-withdrawal/version')::uuid;
    IF holders IS NOT NULL THEN
        RAISE EXCEPTION 'cannot revert solo-grants-offer-withdrawal: [%] hold Solo v8', holders;
    END IF;
END $$;

-- Published versions are append-only and superseding happens once; this
-- change's own rows are the exception, undone while the guard is lifted.
-- The meters, the payment plans and the set go with the version.
ALTER TABLE registry.offer_versions DISABLE TRIGGER offer_versions_immutable;
DELETE FROM registry.offer_versions WHERE id = md5('solo-grants-offer-withdrawal/version')::uuid;
UPDATE registry.offer_versions SET superseded_at = NULL WHERE id = md5('solo-grants-page-editor/version')::uuid;
ALTER TABLE registry.offer_versions ENABLE TRIGGER offer_versions_immutable;

-- Only the resource that the deploy made, and only while nothing else sells it. The import may do so by now.
DELETE FROM registry.resources r
 WHERE r.id = md5('solo-grants-offer-withdrawal/resource')::uuid
   AND NOT EXISTS (SELECT 1 FROM registry.offer_versions v WHERE v.resource_id = r.id)
   AND NOT EXISTS (SELECT 1 FROM registry.offer_version_resources s WHERE s.resource_id = r.id);

COMMIT;
