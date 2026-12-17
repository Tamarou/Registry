-- ABOUTME: Before the shell removes layouts/dashboard, default and teacher and app.css section 13, stop the deploy on every edited template copy that uses them.
-- ABOUTME: Stamps each unedited copy that uses them but no refresh would move, naming it in a NOTICE, so registry's import moves it.

-- Deploy registry:shell-precheck to pg
-- requires: homes-precheck-remedy

BEGIN;

-- No client_min_messages = warning here: the NOTICEs are this change's report.

-- The shell moves registry's templates onto layouts/app, then removes three
-- layouts and section 13 (UTILITY CLASSES) of public/css/app.css. A template
-- uses them when it
--
--   names a layout: `layout 'dashboard'`, `layout "teacher"`, `layout('default')`,
--     `layout => 'default'`, or `extends 'layouts/dashboard'`; or
--   uses a class: a whole token of a class attribute (`class="..."`,
--     `class='...'`, unquoted `class=...`, a tag helper's `class => '...'`,
--     `className = '...'` or `className += '...'`) or of a
--     `classList.add/remove/toggle/replace(...)` call names one of section
--     13's classes, listed below as the section has them. A quoted attribute
--     runs past quotes inside its `<% ... %>` tags
--     (`class="<%= $x ? "d-none" : "" %>"`).
--
-- Template->refresh_tenant_copies moves a tenant copy only when its import
-- stamp matches its content, and import_from_file leaves a row whose stamp
-- does not, so every row whose stamp does not match (NULL included) keeps its
-- body when registry's moves. Such a row that uses the layouts or classes is:
--
--   edited:    in a tenant, its content differs from registry's (or registry
--              has none); in registry, it carries a stamp naming other content.
--              The deploy stops on it.
--   unstamped: a tenant copy whose content still equals registry's (its stamp
--              absent, or naming other content), so nothing is lost yet, but
--              nothing marks it unedited. Left so, it would keep naming a layout
--              whose row remove-old-layout-rows deletes and whose file is gone.
--              The change stamps it with its own content, as `registry template
--              import <tenant> <name>` would, and a NOTICE names it; registry's
--              import then refreshes it onto the shell with the rest. A copy edited
--              between the read and the stamp is not stamped: it is judged again on
--              what it now holds, as an edited copy, and stops the deploy if it
--              still uses them.
--
-- A registry row with no stamp is not named: import reads it as predating
-- stamping and writes the file over it. The three layouts' own rows are what is
-- removed, and are not named.
--
-- Every edited row in every schema is collected first and raised once, so a
-- single run lists them all, and the raise rolls back every stamp. The stamps
-- are the only rows the change writes.
DO $$
DECLARE
    layout_re CONSTANT text :=
        $re$\mlayout\s*(?:=>\s*|\(\s*)?['"](?:layouts/)?(dashboard|default|teacher)['"]|\mextends\s*(?:\(\s*)?['"]layouts/(dashboard|default|teacher)['"]$re$;
    class_re  CONSTANT text :=
        $re$\mclass(?:Name)?\s*\+?=>?\s*(?:"((?:<%(?:[^%]|%[^>])*%>|[^"])*)"|'((?:<%(?:[^%]|%[^>])*%>|[^'])*)'|([^\s"'>]+))|\mclassList\.(?:add|remove|toggle|replace)\s*\(([^)]*)\)$re$;
    classes   CONSTANT text[] := ARRAY[
        'd-none', 'd-block', 'd-inline', 'd-inline-block', 'd-flex', 'd-inline-flex', 'd-grid',
        'flex-row', 'flex-column', 'flex-wrap', 'flex-nowrap',
        'justify-start', 'justify-center', 'justify-end', 'justify-between', 'justify-around', 'justify-evenly',
        'items-start', 'items-center', 'items-end', 'items-baseline', 'items-stretch',
        'p-0', 'p-1', 'p-2', 'p-3', 'p-4', 'p-5', 'p-6', 'p-8',
        'm-0', 'm-1', 'm-2', 'm-3', 'm-4', 'm-5', 'm-6', 'm-8',
        'mb-0', 'mb-1', 'mb-2', 'mb-3', 'mb-4', 'mb-5', 'mb-6', 'mb-8',
        'mt-0', 'mt-1', 'mt-2', 'mt-3', 'mt-4', 'mt-5', 'mt-6', 'mt-8',
        'text-left', 'text-center', 'text-right', 'text-justify',
        'text-xs', 'text-sm', 'text-base', 'text-lg', 'text-xl', 'text-2xl', 'text-3xl',
        'text-primary', 'text-secondary', 'text-success', 'text-danger', 'text-warning', 'text-info', 'text-muted',
        'font-normal', 'font-medium', 'font-semibold', 'font-bold',
        'bg-primary', 'bg-secondary', 'bg-success', 'bg-danger', 'bg-warning', 'bg-info', 'bg-light', 'bg-white',
        'sr-only'
    ];
    s       name;
    uses_q  text;
    hit     record;
    again   record;
    stamped int;
    edited  text[] := '{}';
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.templates', s)) IS NULL;
        uses_q := format($f$
            SELECT t.name, t.content,
                   CASE WHEN $3 THEN t.metadata->>'imported_sha256' IS NOT NULL
                        ELSE r.content IS DISTINCT FROM t.content END AS edited,
                   concat_ws('; ',
                       'layout ''' || coalesce(lm.layout[1], lm.layout[2]) || '''',
                       'classes ' || array_to_string(used.classes, ', ')) AS uses
              FROM %1$I.templates t
              LEFT JOIN registry.templates r ON r.name = t.name
             CROSS JOIN LATERAL regexp_match(t.content, $1) AS lm(layout)
             CROSS JOIN LATERAL (
                   SELECT array_agg(DISTINCT tok ORDER BY tok) AS classes
                     FROM regexp_matches(t.content, $2, 'g') m,
                          regexp_split_to_table(concat_ws(' ', m[1], m[2], m[3], m[4]), '[^A-Za-z0-9_-]+') tok
                    WHERE tok = ANY ($4)
                   ) used
             WHERE t.metadata->>'imported_sha256' IS DISTINCT FROM encode(sha256(convert_to(t.content, 'UTF8')), 'hex')
               AND t.name NOT IN ('layouts/dashboard', 'layouts/default', 'layouts/teacher')
               AND (lm.layout IS NOT NULL OR used.classes IS NOT NULL)
               AND ($5::text IS NULL OR t.name = $5)
             ORDER BY t.name
        $f$, s);
        FOR hit IN EXECUTE uses_q USING layout_re, class_re, s = 'registry', classes, NULL::text
        LOOP
            IF hit.edited THEN
                edited := edited || format('%s.%s (%s)', s, hit.name, hit.uses);
            ELSIF s = 'registry' THEN
                CONTINUE;
            ELSE
                -- Only the content read above, which equals registry's: an edit committed since
                -- then is the tenant's, and a stamp would have the refresh overwrite it.
                EXECUTE format($f$
                    UPDATE %I.templates
                       SET metadata = coalesce(metadata, '{}')
                                      || jsonb_build_object('imported_sha256', encode(sha256(convert_to(content, 'UTF8')), 'hex'))
                     WHERE name = $1 AND content = $2
                $f$, s) USING hit.name, hit.content;
                GET DIAGNOSTICS stamped = ROW_COUNT;
                IF stamped = 0 THEN
                    -- Judged again on what it holds now, as any edited copy is.
                    EXECUTE uses_q INTO again USING layout_re, class_re, false, classes, hit.name;
                    IF again.edited IS TRUE THEN
                        edited := edited || format('%s.%s (%s; edited while the deploy read it)', s, hit.name, again.uses);
                    ELSE
                        RAISE NOTICE 'shell-precheck: %.% changed while the deploy read it; left it unstamped, as an edit',
                            s, hit.name;
                    END IF;
                    CONTINUE;
                END IF;
                RAISE NOTICE 'shell-precheck: %.% uses % and equals registry''s; stamped it, so the refresh moves it onto the shell',
                    s, hit.name, hit.uses;
            END IF;
        END LOOP;
    END LOOP;

    IF cardinality(edited) > 0 THEN
        RAISE EXCEPTION 'shell-precheck: % edited template copies use a layout or class the shell removes, and would keep them: %',
            cardinality(edited), array_to_string(edited, ', ')
            USING HINT = 'Bring each copy in line with registry''s template, or carry its edits onto the shell, and deploy again.';
    END IF;
END $$;

COMMIT;
