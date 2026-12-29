-- ABOUTME: The names and descriptions of the shipped workflows in plain words, in registry and every tenant schema: a name is that of the menu.
-- ABOUTME: Only a text that Registry shipped is replaced, whatever its blanks. Another one is kept, as is a name whose successor is taken, and a NOTICE names the workflow.

-- Deploy registry:workflow-plain-words to pg
-- requires: workflow-run-steps

BEGIN;

-- No client_min_messages = warning here: the NOTICE is the deploy's report of what it kept. An import
-- always stores a description, so a row without one is not reported.

-- `workflow import` leaves an existing workflow alone, so the words of a YAML file reach no stored row.
-- t/database/workflow-plain-words.t holds these equal to the files. The second of admin-dashboard is of an earlier release.
CREATE TEMPORARY TABLE plain_words (slug text, old_name text, new_name text, old_description text, new_description text) ON COMMIT DROP;
INSERT INTO plain_words VALUES
    ('admin-dashboard', 'Admin Dashboard', 'Admin Dashboard', 'Single-step admin dashboard. Loads overview stats, program data, events, waitlist, and notifications. Filter actions use stay semantics. Admin tools (drop/transfer approval, program creation) launch via callcc continuations.', 'See how your programs, bookings and waitlists stand, and what is waiting for you.'),
    ('admin-dashboard', 'Admin Dashboard', 'Admin Dashboard', 'Single-step admin dashboard. Loads overview stats, program data, events, waitlist, and notifications. Filter actions use stay semantics. Admin tools (drop/transfer approval, template editor, program creation) launch via callcc continuations.', 'See how your programs, bookings and waitlists stand, and what is waiting for you.'),
    ('in-studio-class-setup', 'In-studio Class Setup', 'Class setup', 'Define a class and publish an offer covering its occurrences', 'Set up a class that people book by the date, and publish its price.'),
    ('in-studio-schedule', 'In-studio Schedule', 'Class schedule', 'Generate a class''s occurrences from a weekly pattern', 'Add the dates of a class, from the weekdays and the time it meets.'),
    ('location-management', 'Location Management', 'Locations', 'Create or edit the locations where programs are held', 'Add or change the places where your programs are held.'),
    ('offer-publishing', 'Offer Publishing', 'Payments', 'Name an offer for one of your resources, price it and publish it', 'Connect your Stripe account, and publish the prices and terms that families buy.'),
    ('platform-dashboard', 'Platform dashboard', 'Platform dashboard', 'The platform admin''s home, with the platform''s pages and panels', 'Start here to reach the pages of the platform.'),
    ('platform-revenue', 'Revenue', 'Revenue', 'The revenue share each tenant''s charges recorded', 'See the share that Registry has of what each tenant took in.'),
    ('platform-runbook', 'Runbook', 'Runbook', 'Payments with money owed back to families, and shares awaiting a decision', 'See the payments of which money is owed back to families, and the shares that wait for a decision.'),
    ('platform-settings', 'Platform settings', 'Settings', 'Every platform setting, its value and what applies when it is not set', 'See and change the settings of the platform.'),
    ('platform-tenants', 'Tenants', 'Tenants', 'The tenant fleet, with what is wrong with each tenant''s provisioning', 'See every tenant, and what is wrong with how one was set up.'),
    ('platform-usage', 'Usage', 'Usage', 'Metered uses per tenant and meter, and the resource limits', 'See how much each tenant uses, and change the limits.'),
    ('program-creation', 'Program Creation', 'Program Creation', 'Workflow for creating new programs. Admin selects a program type, fills in curriculum details and scheduling requirements, reviews everything, and the system creates the Project record.', 'Add a program: its type, what is taught in it, and what it needs.'),
    ('program-location-assignment', 'Program Location Assignment', 'Program Location Assignment', 'Workflow for assigning programs to locations and generating events', 'Choose where a program is held, and add its dates there.'),
    ('program-setup', 'Program Setup', 'Program setup', 'Guided setup for getting a program live -- program types, locations, the program itself, sessions, and pricing', 'See what is left to do before families can book a program, and do it.'),
    ('program-type-management', 'Program Type Management', 'Program Type Management', 'Create or edit the program types that programs can be associated with', 'Add or change the kinds of programs you offer, such as after-school or summer camp.'),
    ('registry-storefront', 'Registry Storefront', 'Registry Storefront', 'Public-facing landing page for the platform itself, leading into tenant onboarding', 'See the public front page of Registry, from which a new tenant signs up.'),
    ('session-setup', 'Session Setup', 'Session Setup', 'Create a program, add its sessions, and publish a price over some of them', 'Add the sessions of a program with their days and places, and publish a price for them.'),
    ('tenant-storefront', 'Tenant Storefront', 'Tenant Storefront', 'Public-facing landing page and program listing for a tenant', 'See your public page, where families find your programs and book them.'),
    ('user-creation', 'User Creation', 'People', 'A workflow to create new users', 'See your staff and admins, and add a person.');

-- A signup that is still open has copied the old words, and the loop would not see its tenant. This waits for it.
LOCK TABLE registry.tenants IN SHARE ROW EXCLUSIVE MODE;

-- A name is unique in a schema, and a tenant may have built a workflow that is called "Payments". The words of one
-- tenant stop nobody's deploy: that name stays with whoever has it. Each is tried by itself, so that this holds too for a
-- workflow which is built while this runs. No new name is the old name of another, so their order does not matter.
--
-- A table of workflows without authored_by would stop this. workflow-provenance gave the column to every schema and
-- changes since then read it without asking, so there is no such schema that would have come this far.
DO $$
DECLARE
    s    name;
    p    record;
    kept record;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.workflows', s)) IS NULL;

        FOR p IN SELECT DISTINCT slug, old_name, new_name FROM plain_words WHERE old_name <> new_name ORDER BY slug LOOP
            BEGIN
                EXECUTE format('UPDATE %I.workflows SET name = $1 WHERE slug = $2 AND authored_by = ''registry'' AND name = $3', s)
                  USING p.new_name, p.slug, p.old_name;
            EXCEPTION WHEN unique_violation THEN
                RAISE NOTICE 'workflow-plain-words: kept the name of %.%, because another workflow there is called %', s, p.slug, p.new_name;
            END;
        END LOOP;
        EXECUTE format($f$
            UPDATE %I.workflows w SET description = p.new_description FROM plain_words p
             WHERE w.slug = p.slug AND w.authored_by = 'registry'
               AND btrim(regexp_replace(w.description, '\s+', ' ', 'g')) = p.old_description
        $f$, s);
        FOR kept IN EXECUTE format($f$
            SELECT DISTINCT w.slug FROM %I.workflows w JOIN plain_words p USING (slug)
             WHERE w.authored_by = 'registry' AND w.description IS NOT NULL AND (w.name NOT IN (p.old_name, p.new_name) OR w.description IS DISTINCT FROM p.new_description)
             ORDER BY w.slug
        $f$, s)
        LOOP
            RAISE NOTICE 'workflow-plain-words: kept the words of %.%, which are not those that Registry shipped', s, kept.slug;
        END LOOP;
    END LOOP;
END $$;

COMMIT;
