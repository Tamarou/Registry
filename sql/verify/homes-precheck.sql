-- ABOUTME: Verify the homes pre-check left no object behind: registry still holds the templates and workflow tables it read.
-- ABOUTME: The edited-copy check is not repeated: tenants may edit their copies after the deploy, and that is theirs to do.

-- Verify registry:homes-precheck on pg

BEGIN;

SELECT name, content, metadata FROM registry.templates WHERE false;
SELECT slug, first_step FROM registry.workflows WHERE false;
SELECT slug, metadata FROM registry.workflow_steps WHERE false;

ROLLBACK;
