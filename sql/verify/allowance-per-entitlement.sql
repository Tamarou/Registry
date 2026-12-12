-- ABOUTME: Verify metering_limits_ok takes per: holder, or entitlement on a run: resource, and nothing else there.
-- ABOUTME: Fails the deploy (sqitch.conf sets deploy.verify) if the widened shape check is not in place.

-- Verify registry:allowance-per-entitlement on pg

BEGIN;

DO $$
BEGIN
    IF NOT registry.metering_limits_ok('[{"resource": "run:r", "units": 1, "per": "entitlement"}]', 'holder')
       OR NOT registry.metering_limits_ok('[{"resource": "r", "units": 1, "per": "holder"}]', 'holder')
       OR NOT registry.metering_limits_ok('[{"resource": "r", "units": 1}]', 'holder') THEN
        RAISE EXCEPTION 'metering_limits_ok refuses an allowance per holder or per entitlement';
    END IF;
    IF registry.metering_limits_ok('[{"resource": "r", "units": 1, "per": "pack"}]', 'holder')
       OR registry.metering_limits_ok('[{"resource": "r", "units": 1, "per": 1}]', 'holder')
       OR registry.metering_limits_ok('[{"resource": "email sending", "units": 1, "per": "entitlement"}]', 'holder') THEN
        RAISE EXCEPTION 'metering_limits_ok takes a per other than holder or entitlement';
    END IF;
END $$;

ROLLBACK;
