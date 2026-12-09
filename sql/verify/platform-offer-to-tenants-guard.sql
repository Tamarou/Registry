-- ABOUTME: Verify registry's offer versions carry the guard keeping a current platform offer to tenants.
-- ABOUTME: Without it a new Solo version could leave signup with no offer to grant.

-- Verify registry:platform-offer-to-tenants-guard on pg
-- Note: the deploy script's comment names TenantPayment::_platform_offer_to_tenants, which is gone (deployed scripts are not edited); its predicate now lives in Registry::DAO::OfferVersion->platform_offer_rows.

BEGIN;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_trigger
                    WHERE tgrelid = 'registry.offer_versions'::regclass
                      AND tgname = 'offer_versions_keep_platform_offer'
                      AND tgdeferrable AND tginitdeferred) THEN
        RAISE EXCEPTION 'registry.offer_versions has no deferred offer_versions_keep_platform_offer trigger';
    END IF;
END $$;

ROLLBACK;
