-- Verify registry:summer-camp-module on pg

BEGIN;

SET client_min_messages = 'warning';
SET search_path TO registry, public;

-- Verify location table columns
SELECT
    address_street,
    address_city,
    address_state,
    address_zip,
    capacity,
    contact_info,
    facilities,
    latitude,
    longitude
FROM locations
WHERE false;

-- Verify event table columns
SELECT
    event_type,
    status
FROM events
WHERE false;

-- sessions, session_teachers, pricing (renamed pricing_plans) and enrollments,
-- which this change also touched, are dropped by drop-old-after-school-tables;
-- every verify runs against the final schema.

ROLLBACK;
