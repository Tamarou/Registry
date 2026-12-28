-- ABOUTME: Verify the homes pre-check's remedy left no object behind: registry still holds the templates it read.
-- ABOUTME: The named copies are not checked again: stamping them is the operator's step, after the deploy.

-- Verify registry:homes-precheck-remedy on pg

BEGIN;

SELECT name, content, metadata FROM registry.templates WHERE false;
SELECT slug FROM registry.tenants WHERE false;

ROLLBACK;
