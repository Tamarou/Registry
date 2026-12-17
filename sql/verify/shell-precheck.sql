-- ABOUTME: Verify the shell pre-check: registry still holds the templates and tenants it read, and no tenant copy equal to
-- ABOUTME: registry's that names a removed layout is left without a stamp of its own content, which would keep it off the shell.

-- Verify registry:shell-precheck on pg

BEGIN;

SELECT name, content, metadata FROM registry.templates WHERE false;
SELECT slug FROM registry.tenants WHERE false;

-- The edited-copy check is not repeated: tenants may edit their copies after
-- the deploy, and that is theirs to do. A copy still equal to registry's is no
-- edit, and the deploy stamped every such copy naming a removed layout.
DO $$
DECLARE
    layout_re CONSTANT text :=
        $re$\mlayout\s*(?:=>\s*|\(\s*)?['"](?:layouts/)?(dashboard|default|teacher)['"]|\mextends\s*(?:\(\s*)?['"]layouts/(dashboard|default|teacher)['"]$re$;
    s        name;
    unmoved  text[];
BEGIN
    FOR s IN SELECT slug::name FROM registry.tenants WHERE slug != 'registry' LOOP
        CONTINUE WHEN to_regclass(format('%I.templates', s)) IS NULL;
        EXECUTE format($f$
            SELECT coalesce(array_agg(%1$L || '.' || t.name ORDER BY t.name), '{}')
              FROM %1$I.templates t
              JOIN registry.templates r ON r.name = t.name AND r.content = t.content
             WHERE t.content ~ $1
               AND t.name NOT IN ('layouts/dashboard', 'layouts/default', 'layouts/teacher')
               AND t.metadata->>'imported_sha256' IS DISTINCT FROM encode(sha256(convert_to(t.content, 'UTF8')), 'hex')
        $f$, s) USING layout_re INTO STRICT unmoved;
        IF cardinality(unmoved) > 0 THEN
            RAISE EXCEPTION 'shell-precheck verify: unstamped copies would keep a removed layout: %', array_to_string(unmoved, ', ');
        END IF;
    END LOOP;
END $$;

ROLLBACK;
