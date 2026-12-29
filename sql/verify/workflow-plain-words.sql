-- ABOUTME: Verify that no workflow by Registry still has a name or a description of an earlier release, in registry or a tenant schema.
-- ABOUTME: Words that are neither the old nor the new are the tenant's own, which the deploy kept, and pass. So does an old name whose successor another workflow has.

-- Verify registry:workflow-plain-words on pg

BEGIN;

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

DO $$
DECLARE
    s   name;
    old text;
BEGIN
    FOR s IN
        SELECT 'registry'::name
        UNION ALL
        SELECT slug::name FROM registry.tenants WHERE slug != 'registry'
    LOOP
        CONTINUE WHEN to_regclass(format('%I.workflows', s)) IS NULL;

        EXECUTE format($f$
            SELECT min(w.slug) FROM %I.workflows w JOIN plain_words p USING (slug)
             WHERE w.authored_by = 'registry'
               AND (   w.name = p.old_name AND p.old_name <> p.new_name
                        AND NOT EXISTS (SELECT 1 FROM %I.workflows other WHERE other.name = p.new_name)
                    OR btrim(regexp_replace(w.description, '\s+', ' ', 'g')) = p.old_description )
        $f$, s, s) INTO old;
        IF old IS NOT NULL THEN
            RAISE EXCEPTION 'workflow-plain-words: %.% has the words of an earlier release', s, old;
        END IF;
    END LOOP;
END $$;

ROLLBACK;
