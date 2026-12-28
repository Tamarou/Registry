-- ABOUTME: Delete registry's rows for layouts/dashboard, default and teacher, which the shell (layouts/app) replaced.
-- ABOUTME: A data change only: a release still serving reads these layouts from its own files when no row is found.

-- Deploy registry:remove-old-layout-rows to pg
-- requires: background-workflows

BEGIN;

-- `template import registry` imports every templates/**/*.html.ep, layouts
-- included, and never deletes a row whose file is gone, so registry keeps a row
-- for each removed layout until this deletes it. The renderer (DBTemplates)
-- indexes registry's names at boot and falls back to the file when a lookup
-- finds no row, so a release booted with these names still renders them from
-- its own files. Tenants hold no layout rows: the renderer never serves a name
-- registry lacks, so a tenant row is not touched here.
DELETE FROM registry.templates
 WHERE name IN ('layouts/dashboard', 'layouts/default', 'layouts/teacher');

COMMIT;
