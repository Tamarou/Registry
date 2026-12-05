-- Verify seed-registry-storefront
SET search_path TO registry, public;
SELECT id FROM projects WHERE slug = 'tiny-art-empire';
-- Its sessions row went with the sessions table (drop-old-after-school-tables).
