-- ABOUTME: Verify registry and every tenant schema carry the PriceOps resource and offer tables.
-- ABOUTME: Checked per schema, because a tenant's offers live in its own schema.

-- Verify registry:priceops-offer-versions on pg

BEGIN;

DO $$
DECLARE
    s name;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN NOT EXISTS (
            SELECT 1 FROM information_schema.schemata WHERE schema_name = s
        );
        IF to_regclass(format('%I.resources', s)) IS NULL THEN
            RAISE EXCEPTION 'resources missing in schema %', s;
        END IF;
        IF to_regclass(format('%I.offers', s)) IS NULL THEN
            RAISE EXCEPTION 'offers missing in schema %', s;
        END IF;
        IF to_regclass(format('%I.offer_versions', s)) IS NULL THEN
            RAISE EXCEPTION 'offer_versions missing in schema %', s;
        END IF;
        -- Without it an offer can have two current versions. Matched by
        -- definition: clone_schema copies the index under its own default name.
        IF NOT EXISTS (
            SELECT 1 FROM pg_indexes
             WHERE schemaname = s AND tablename = 'offer_versions'
               AND indexdef LIKE 'CREATE UNIQUE INDEX % (offer_id) WHERE %published_at IS NOT NULL%superseded_at IS NULL%'
        ) THEN
            RAISE EXCEPTION 'offer_versions_one_current_per_offer missing in schema %', s;
        END IF;
        -- The trigger is the enforcement; without it published terms are editable.
        IF NOT EXISTS (
            SELECT 1 FROM pg_trigger
             WHERE tgrelid = format('%I.offer_versions', s)::regclass
               AND tgname = 'offer_versions_immutable'
        ) THEN
            RAISE EXCEPTION 'offer_versions_immutable trigger missing in schema %', s;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
