-- ABOUTME: Verify Solo v5 is published with email sending, its two meters and the 200 bulk-email allowance, and v4 is superseded.
-- ABOUTME: Also fails while the unverified-tenant daily mail cap setting remains.

-- Verify registry:solo-v5-metering on pg

BEGIN;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM registry.offer_versions
                    WHERE id = md5('solo-v5-metering/version')::uuid AND published_at IS NOT NULL
                      AND policies->'allowances'->0->>'units' = '200')
    OR NOT EXISTS (SELECT 1 FROM registry.offer_versions
                    WHERE id = md5('retire-old-workflows/version')::uuid AND superseded_at IS NOT NULL)
    OR NOT EXISTS (SELECT 1 FROM registry.offer_version_resources
                    WHERE offer_version_id = md5('solo-v5-metering/version')::uuid
                      AND resource_id = '00000000-0000-0000-0001-000000000002')
    OR (SELECT count(*) FROM registry.offer_version_meters
         WHERE offer_version_id = md5('solo-v5-metering/version')::uuid
           AND meter_key IN ('email_sends', 'workflow_runs') AND unit_price_cents = 0 AND currency = 'usd') <> 2
    OR EXISTS (SELECT 1 FROM registry.platform_settings WHERE key = 'unverified_tenant_daily_mail_cap')
    THEN
        RAISE EXCEPTION 'Solo v5 is not published with its meters and allowance, or the daily mail cap setting remains';
    END IF;
END $$;

ROLLBACK;
