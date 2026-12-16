-- ABOUTME: Before the default homes are set, stop the deploy on every edited tenant copy of a home template, naming each one.
-- ABOUTME: Names in NOTICEs each schema whose home metadata the default homes will skip, and each unstamped copy no refresh will move.

-- Deploy registry:homes-precheck to pg
-- requires: user-creation-people-landing

BEGIN;

-- No client_min_messages = warning here: the NOTICEs naming the skipped
-- schemas are this change's report.

-- The homes are admin-dashboard and tenant-storefront. Their home templates
-- are the rows named under each workflow's slug. Template->refresh_tenant_copies
-- moves a copy only when its import stamp matches its content, so every copy
-- whose stamp does not (NULL included) keeps its body when registry's changes,
-- and loses the new homes' navigation. Such a copy is either:
--
--   edited:    its content differs from registry's. The deploy stops on it.
--   unstamped: its content still equals registry's, so nothing is lost yet,
--              but nothing marks it unedited. A NOTICE names it, for the
--              operator to stamp before the homes' templates change:
--              `registry template import <tenant>` stamps a copy with no
--              stamp, but reads a stamp naming other content as an edit, so
--              that stamp has to be cleared first.
--
-- Today's default first-step metadata is none: NULL, or an empty object.
--
-- Every edited row in every schema is collected first and raised once, so a
-- single run lists them all. The change writes nothing.
DO $$
DECLARE
    s      name;
    hit    record;
    edited text[] := '{}';
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        IF to_regclass(format('%I.workflows', s)) IS NOT NULL
           AND to_regclass(format('%I.workflow_steps', s)) IS NOT NULL THEN
            FOR hit IN EXECUTE format($f$
                SELECT w.slug FROM %1$I.workflow_steps st JOIN %1$I.workflows w ON w.id = st.workflow_id
                 WHERE w.slug IN ('admin-dashboard', 'tenant-storefront') AND st.slug = w.first_step
                   AND coalesce(st.metadata, '{}'::jsonb) <> '{}'::jsonb
                 ORDER BY w.slug
            $f$, s)
            LOOP
                RAISE NOTICE 'homes-precheck: %.% first-step metadata differs from the default; the default homes will skip it', s, hit.slug;
            END LOOP;
        END IF;

        CONTINUE WHEN s = 'registry' OR to_regclass(format('%I.templates', s)) IS NULL;
        FOR hit IN EXECUTE format($f$
            SELECT t.name, r.content IS DISTINCT FROM t.content AS edited, t.metadata ? 'imported_sha256' AS stamped
              FROM %1$I.templates t LEFT JOIN registry.templates r ON r.name = t.name
             WHERE split_part(t.name, '/', 1) IN ('admin-dashboard', 'tenant-storefront')
               AND t.metadata->>'imported_sha256' IS DISTINCT FROM encode(sha256(convert_to(t.content, 'UTF8')), 'hex')
             ORDER BY t.name
        $f$, s)
        LOOP
            IF hit.edited THEN
                edited := edited || format('%s.%s', s, hit.name);
            ELSIF hit.stamped THEN
                RAISE NOTICE 'homes-precheck: %.% has a stamp naming other content, so no refresh will move it; remove its imported_sha256 and run `registry template import %` to stamp it',
                    s, hit.name, s;
            ELSE
                RAISE NOTICE 'homes-precheck: %.% is unstamped, so no refresh will move it; run `registry template import %` to stamp it',
                    s, hit.name, s;
            END IF;
        END LOOP;
    END LOOP;

    IF cardinality(edited) > 0 THEN
        RAISE EXCEPTION 'homes-precheck: % edited home template copies would keep their old bodies and lose the homes'' navigation: %',
            cardinality(edited), array_to_string(edited, ', ')
            USING HINT = 'Bring each copy in line with registry''s template, or move its edits there, and deploy again.';
    END IF;
END $$;

COMMIT;
