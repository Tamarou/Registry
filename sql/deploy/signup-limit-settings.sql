-- ABOUTME: Seeds the signup limit signups_per_ip_per_day as a platform_settings row with no value set.
-- ABOUTME: NULL leaves the code default (1 studio per IP per rolling 24 hours) in force.
-- Deploy registry:signup-limit-settings to pg
-- requires: retire-registry-storefront-session
--
-- How many studios one IP may create a day, as a row Alex can change rather
-- than a constant that needs a deploy: one is the number perigrin asked for
-- while new tenants are let to kick the tires.
--
-- NULL means not set: the code default applies. That is deliberately distinct
-- from 0, which means no signups at all from any address -- collapsing them either way is a bug
-- with teeth, as platform_settings.value's COMMENT says.

BEGIN;

SET client_min_messages = 'warning';
SET search_path TO registry, public;

INSERT INTO platform_settings (key, value, description, default_note)
VALUES (
    'signups_per_ip_per_day',
    NULL,
    'How many studios may be created from one IP address in any rolling 24 hours. Applies to public signup only. Set to 0 to refuse every signup.',
    'Not set: 1 a day.'
)
ON CONFLICT (key) DO NOTHING;

COMMIT;
