-- ABOUTME: Verify copy_user resets the finances flag in the copy.
-- ABOUTME: Without it a grant in registry would be carried into every studio a user is copied to.

-- Verify registry:copy-user-resets-finances on pg

BEGIN;

DO $$
BEGIN
    IF pg_get_functiondef('registry.copy_user(text,uuid,text)'::regprocedure) NOT LIKE '%finances = false%' THEN
        RAISE EXCEPTION 'copy_user does not reset finances';
    END IF;
END $$;

ROLLBACK;
