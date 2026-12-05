-- ABOUTME: Verify registry holds no tiny-art-empire project and no program type with enrollment_rules or default_price.
-- ABOUTME: Registry only.

-- Verify registry:retire-registry-storefront-session on pg

BEGIN;

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM registry.projects WHERE slug = 'tiny-art-empire') THEN
        RAISE EXCEPTION 'registry still holds the tiny-art-empire project';
    END IF;
    IF EXISTS (SELECT 1 FROM registry.program_types
                WHERE jsonb_exists_any(config, ARRAY['enrollment_rules', 'default_price'])) THEN
        RAISE EXCEPTION 'a registry program type still has enrollment_rules or default_price';
    END IF;
END $$;

ROLLBACK;
