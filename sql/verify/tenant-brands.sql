-- ABOUTME: Verify registry.tenant_brands has its CHECKs, no row holds a partial logo triple, and the platform's row exists.
-- ABOUTME: Fails naming what is missing or which tenant's row breaks the rule.

-- Verify registry:tenant-brands on pg

BEGIN;

DO $$
DECLARE
    checks int;
    broken uuid;
BEGIN
    SELECT count(*) INTO checks
      FROM pg_constraint
     WHERE conrelid = 'registry.tenant_brands'::regclass AND contype = 'c';
    IF checks < 6 THEN
        RAISE EXCEPTION 'registry.tenant_brands has % CHECK constraints, expected 6', checks;
    END IF;
    PERFORM 1 FROM pg_constraint
     WHERE conrelid = 'registry.tenant_brands'::regclass AND conname = 'tenant_brands_logo_triple';
    IF NOT FOUND THEN
        RAISE EXCEPTION 'registry.tenant_brands lacks its logo-triple CHECK';
    END IF;

    SELECT tenant_id INTO broken FROM registry.tenant_brands
     WHERE NOT ((logo IS NULL) = (logo_type IS NULL) AND (logo IS NULL) = (logo_sha256 IS NULL))
     LIMIT 1;
    IF broken IS NOT NULL THEN
        RAISE EXCEPTION 'tenant %''s brand holds a partial logo triple', broken;
    END IF;

    PERFORM 1 FROM registry.tenant_brands WHERE tenant_id = '00000000-0000-0000-0000-000000000000';
    IF NOT FOUND THEN
        RAISE EXCEPTION 'the platform tenant''s brand row is missing';
    END IF;
END $$;

ROLLBACK;
