-- ABOUTME: registry.tenants.message_reach: whom a tenant's program and session messages reach, the payers, the attendees or both.
-- ABOUTME: NULL means the default, payers and attendees, so every tenant, existing ones included, starts there without a backfill.

-- Deploy registry:tenant-message-reach to pg
-- requires: program-creation-admin-only

BEGIN;

SET client_min_messages = 'warning';

-- Beside the tenant's other settings (magic_link_expiry_hours). Nullable with no
-- default: a release still serving neither reads nor writes it.
ALTER TABLE registry.tenants
    ADD COLUMN IF NOT EXISTS message_reach text
        CONSTRAINT tenants_message_reach_known
            CHECK (message_reach IS NULL OR message_reach IN ('payers', 'attendees', 'payers_and_attendees'));

COMMENT ON COLUMN registry.tenants.message_reach IS
    'Whom program and session messages reach: payers, attendees or payers_and_attendees; NULL means payers_and_attendees. A sender may narrow it for one message.';

COMMIT;
