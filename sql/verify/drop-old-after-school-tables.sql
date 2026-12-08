-- ABOUTME: Verify none of the ten old tables, the waitlist position function or the pricing plan trigger functions remain in any schema.
-- ABOUTME: Checks registry and every tenant schema, and that the revert's saved shapes exist.

-- Verify registry:drop-old-after-school-tables on pg

BEGIN;

SELECT 1 / count(*) FROM public.old_after_school_shapes WHERE schema_name = 'registry';

DO $$
DECLARE
    s name;
    t text;
    f text;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regnamespace(quote_ident(s)) IS NULL;

        FOREACH t IN ARRAY ARRAY['drop_requests', 'transfer_requests', 'waitlist', 'attendance_records',
                                 'payment_items', 'enrollments', 'session_events', 'session_teachers',
                                 'sessions', 'pricing_plans'] LOOP
            IF to_regclass(format('%I.%I', s, t)) IS NOT NULL THEN
                RAISE EXCEPTION 'schema % still has the old table %', s, t;
            END IF;
        END LOOP;

        FOREACH f IN ARRAY ARRAY['get_next_waitlist_position(uuid)', 'pricing_plan_family_default()',
                                 'pricing_plan_terms_immutable()'] LOOP
            IF to_regprocedure(format('%I.%s', s, f)) IS NOT NULL THEN
                RAISE EXCEPTION 'schema % still has the old function %', s, f;
            END IF;
        END LOOP;
    END LOOP;
END $$;

ROLLBACK;
