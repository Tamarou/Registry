-- ABOUTME: Names each unedited, unstamped copy of a home template again, with a remedy that stamps that copy alone.
-- ABOUTME: Replaces homes-precheck's advice, whose bare `registry template import <tenant>` overwrites every unstamped copy that differs from its file.

-- Deploy registry:homes-precheck-remedy to pg
-- requires: storefront-family-home

BEGIN;

-- No client_min_messages = warning here: the NOTICEs are this change's report.

-- homes-precheck named the same copies, but advised `registry template import
-- <tenant>`. That imports every file under templates/ into the tenant, and
-- import_from_file reads an unstamped row as one that predates stamping: it
-- writes the file over every unstamped copy whose content differs from it, so a
-- tenant's other unstamped edits would be overwritten with no word. `registry
-- template import <tenant> <name>` imports only the named template.
--
-- A copy is named here when its content equals registry's (so the named import
-- loses nothing) and no stamp matches its content (so no refresh will move it):
--
--   no stamp:     no key, or a JSON null, which import_from_file reads as none
--                 and stamps directly.
--   other stamp:  a stamp naming other content; import reads it as an edit, so
--                 it has to be removed first.
--
-- A copy that differs from registry's is an edit, which homes-precheck stopped
-- the deploy on; one made since is the tenant's, and not named here. The change
-- writes nothing.
DO $$
DECLARE
    s   name;
    hit record;
BEGIN
    FOR s IN SELECT slug::name FROM registry.tenants WHERE slug != 'registry' LOOP
        CONTINUE WHEN to_regclass(format('%I.templates', s)) IS NULL;
        FOR hit IN EXECUTE format($f$
            SELECT t.name, t.metadata->>'imported_sha256' IS NOT NULL AS stamped
              FROM %1$I.templates t JOIN registry.templates r ON r.name = t.name
             WHERE split_part(t.name, '/', 1) IN ('admin-dashboard', 'tenant-storefront')
               AND r.content = t.content
               AND t.metadata->>'imported_sha256' IS DISTINCT FROM encode(sha256(convert_to(t.content, 'UTF8')), 'hex')
             ORDER BY t.name
        $f$, s)
        LOOP
            IF hit.stamped THEN
                RAISE NOTICE 'homes-precheck-remedy: %.% has a stamp naming other content, so no refresh will move it; remove its imported_sha256, then run `registry template import % %` to stamp this copy alone (a bare `registry template import %` would also overwrite every unstamped copy in % that differs from its file)',
                    s, hit.name, s, hit.name, s, s;
            ELSE
                RAISE NOTICE 'homes-precheck-remedy: %.% is unstamped, so no refresh will move it; run `registry template import % %` to stamp this copy alone (a bare `registry template import %` would also overwrite every unstamped copy in % that differs from its file)',
                    s, hit.name, s, hit.name, s, s;
            END IF;
        END LOOP;
    END LOOP;
END $$;

COMMIT;
