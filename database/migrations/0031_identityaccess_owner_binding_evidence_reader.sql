-- IdentityAccess Migration 0031: narrow Runtime reader for immutable O-46 binding evidence.
-- The API Runtime receives EXECUTE on this fixed reader only; it receives no
-- direct SELECT/UPDATE privilege on product_owner_bindings, bootstrap_operations
-- or bootstrap_challenges. SECURITY DEFINER preserves row-locking on the caller's
-- transaction without expanding the Runtime table-privilege boundary.

CREATE FUNCTION identity.resolve_initial_owner_binding_evidence(
    p_installation_id uuid,
    p_setup_operation_id uuid
)
RETURNS TABLE (
    status_code text,
    resolved_installation_id uuid,
    resolved_setup_operation_id uuid,
    resolved_account_id uuid,
    claim_payload_fingerprint_version smallint,
    claim_payload_fingerprint text,
    claim_committed_at_utc timestamptz,
    reason_code text
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, identity, pg_temp
AS $function$
DECLARE
    v_installation_id uuid;
    v_setup_operation_id uuid;
    v_account_id uuid;
    v_account_is_enabled boolean;
    v_challenge_id uuid;
    v_fingerprint_version smallint;
    v_fingerprint bytea;
    v_purpose text;
    v_challenge_consumed_at_utc timestamptz;
    v_challenge_revoked_at_utc timestamptz;
    v_claim_completed_at_utc timestamptz;
BEGIN
    IF p_installation_id IS NULL
       OR p_setup_operation_id IS NULL
       OR p_installation_id = '00000000-0000-0000-0000-000000000000'::uuid
       OR p_setup_operation_id = '00000000-0000-0000-0000-000000000000'::uuid THEN
        RETURN QUERY
        SELECT 'Denied'::text, NULL::uuid, NULL::uuid, NULL::uuid,
               NULL::smallint, NULL::text, NULL::timestamptz,
               'invalid_bootstrap_scope'::text;
        RETURN;
    END IF;

    -- This function is owned by mdgsm_schema_owner. It acquires the same
    -- installation-binding lock as the original adapter while the caller's
    -- transaction remains open. The Runtime role itself has no UPDATE privilege.
    SELECT binding.installation_id, binding.account_id, binding.setup_operation_id
      INTO v_installation_id, v_account_id, v_setup_operation_id
      FROM identity.product_owner_bindings AS binding
     WHERE binding.installation_id = p_installation_id
     FOR SHARE;

    IF NOT FOUND THEN
        RETURN QUERY
        SELECT 'NotBound'::text, NULL::uuid, NULL::uuid, NULL::uuid,
               NULL::smallint, NULL::text, NULL::timestamptz,
               'installation_owner_binding_not_found'::text;
        RETURN;
    END IF;

    IF v_installation_id IS DISTINCT FROM p_installation_id
       OR v_account_id IS NULL
       OR v_account_id = '00000000-0000-0000-0000-000000000000'::uuid
       OR v_setup_operation_id IS NULL
       OR v_setup_operation_id = '00000000-0000-0000-0000-000000000000'::uuid THEN
        RETURN QUERY
        SELECT 'Unavailable'::text, NULL::uuid, NULL::uuid, NULL::uuid,
               NULL::smallint, NULL::text, NULL::timestamptz,
               'installation_binding_identity_invalid'::text;
        RETURN;
    END IF;

    IF v_setup_operation_id IS DISTINCT FROM p_setup_operation_id THEN
        RETURN QUERY
        SELECT 'Denied'::text, NULL::uuid, NULL::uuid, NULL::uuid,
               NULL::smallint, NULL::text, NULL::timestamptz,
               'setup_operation_mismatch'::text;
        RETURN;
    END IF;

    -- The enabled account row is locked with the immutable installation binding.
    SELECT account.is_enabled
      INTO v_account_is_enabled
      FROM identity.accounts AS account
     WHERE account.account_id = v_account_id
     FOR SHARE;

    IF NOT FOUND THEN
        RETURN QUERY
        SELECT 'Unavailable'::text, NULL::uuid, NULL::uuid, NULL::uuid,
               NULL::smallint, NULL::text, NULL::timestamptz,
               'bound_owner_account_missing'::text;
        RETURN;
    END IF;

    IF NOT v_account_is_enabled THEN
        RETURN QUERY
        SELECT 'Denied'::text, NULL::uuid, NULL::uuid, NULL::uuid,
               NULL::smallint, NULL::text, NULL::timestamptz,
               'bound_owner_account_disabled'::text;
        RETURN;
    END IF;

    -- The immutable Claim and its exact consumed Challenge are locked together.
    -- The primary/unique/FK constraints of Migration 0010 guarantee at most one
    -- matching operation and Challenge for the installation and SetupOperationId.
    SELECT operation.challenge_id,
           operation.payload_fingerprint_version,
           operation.payload_fingerprint,
           challenge.purpose,
           challenge.consumed_at_utc,
           challenge.revoked_at_utc,
           operation.completed_at_utc
      INTO v_challenge_id,
           v_fingerprint_version,
           v_fingerprint,
           v_purpose,
           v_challenge_consumed_at_utc,
           v_challenge_revoked_at_utc,
           v_claim_completed_at_utc
      FROM identity.bootstrap_operations AS operation
      JOIN identity.bootstrap_challenges AS challenge
        ON challenge.challenge_id = operation.challenge_id
       AND challenge.installation_id = operation.installation_id
       AND challenge.setup_operation_id = operation.setup_operation_id
     WHERE operation.installation_id = p_installation_id
       AND operation.setup_operation_id = p_setup_operation_id
       AND operation.account_id = v_account_id
     FOR SHARE OF operation, challenge;

    IF NOT FOUND THEN
        RETURN QUERY
        SELECT 'Unavailable'::text, NULL::uuid, NULL::uuid, NULL::uuid,
               NULL::smallint, NULL::text, NULL::timestamptz,
               'matching_owner_claim_receipt_or_challenge_missing'::text;
        RETURN;
    END IF;

    IF v_challenge_id IS NULL
       OR v_challenge_id = '00000000-0000-0000-0000-000000000000'::uuid
       OR v_fingerprint_version IS DISTINCT FROM 1
       OR v_fingerprint IS NULL
       OR pg_catalog.octet_length(v_fingerprint) <> 32
       OR v_purpose IS DISTINCT FROM 'OWNER_BOOTSTRAP'
       OR v_challenge_consumed_at_utc IS NULL
       OR v_challenge_revoked_at_utc IS NOT NULL
       OR v_claim_completed_at_utc IS NULL THEN
        RETURN QUERY
        SELECT 'Unavailable'::text, NULL::uuid, NULL::uuid, NULL::uuid,
               NULL::smallint, NULL::text, NULL::timestamptz,
               'owner_claim_receipt_or_challenge_inconsistent'::text;
        RETURN;
    END IF;

    RETURN QUERY
    SELECT 'BoundOwner'::text,
           v_installation_id,
           v_setup_operation_id,
           v_account_id,
           v_fingerprint_version,
           pg_catalog.encode(v_fingerprint, 'hex'),
           v_claim_completed_at_utc,
           'durable_binding_and_claim_verified'::text;
END;
$function$;

-- Pin ownership explicitly rather than relying on the migration session's current role.
ALTER FUNCTION identity.resolve_initial_owner_binding_evidence(uuid, uuid)
    OWNER TO mdgsm_schema_owner;

-- No PUBLIC, table, write or ownership privilege is granted here. The exact
-- mdgsm_runtime EXECUTE grant is applied by the controlled runtime-grants script.
REVOKE ALL ON FUNCTION identity.resolve_initial_owner_binding_evidence(uuid, uuid) FROM PUBLIC;

COMMENT ON FUNCTION identity.resolve_initial_owner_binding_evidence(uuid, uuid) IS
    'IdentityAccess-owned SECURITY DEFINER read/lock boundary for the immutable O-46 installation Owner binding, enabled Account, append-only Claim and consumed Challenge. Runtime callers receive EXECUTE only and no direct privileges on the three bootstrap evidence tables.';


-- Normal-session Owner authority is exposed through bounded functions as well.
-- The Runtime role never receives direct SELECT on the immutable binding table.
CREATE FUNCTION identity.is_product_owner_account(p_account_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, identity, pg_temp
AS $function$
BEGIN
    IF p_account_id IS NULL
       OR p_account_id = '00000000-0000-0000-0000-000000000000'::uuid THEN
        RETURN FALSE;
    END IF;

    -- Keep the immutable binding and enabled Account stable for the caller's
    -- transaction. A normal read ends this lock with its statement transaction;
    -- a caller-supplied write transaction retains it until commit or rollback.
    PERFORM 1
      FROM identity.product_owner_bindings AS binding
      JOIN identity.accounts AS account
        ON account.account_id = binding.account_id
     WHERE binding.account_id = p_account_id
       AND account.is_enabled
     FOR SHARE OF binding, account;

    RETURN FOUND;
END;
$function$;

ALTER FUNCTION identity.is_product_owner_account(uuid)
    OWNER TO mdgsm_schema_owner;
REVOKE ALL ON FUNCTION identity.is_product_owner_account(uuid) FROM PUBLIC;

COMMENT ON FUNCTION identity.is_product_owner_account(uuid) IS
    'IdentityAccess-owned SECURITY DEFINER lookup for an enabled immutable Product Owner account. Runtime receives EXECUTE only; the function locks the binding and Account rows in the caller transaction.';

CREATE FUNCTION identity.has_live_product_owner_permission(
    p_account_id uuid,
    p_session_id uuid,
    p_credential_version bigint,
    p_permission_key text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, identity, pg_temp
AS $function$
BEGIN
    IF p_account_id IS NULL
       OR p_account_id = '00000000-0000-0000-0000-000000000000'::uuid
       OR p_session_id IS NULL
       OR p_session_id = '00000000-0000-0000-0000-000000000000'::uuid
       OR p_credential_version IS NULL
       OR p_credential_version <= 0
       OR p_permission_key IS NULL
       OR p_permission_key = 'organization.bootstrap.assign_initial_owner_resources' THEN
        RETURN FALSE;
    END IF;

    IF NOT identity.is_product_owner_account(p_account_id) THEN
        RETURN FALSE;
    END IF;

    -- Owner authority is still bounded by the exact live Account/Session,
    -- credential version, active permission catalog entry and ordinary-session
    -- age/lease rules. FOR SHARE preserves these facts through a caller UoW.
    PERFORM 1
      FROM identity.accounts AS account
      JOIN identity.sessions AS session
        ON session.account_id = account.account_id
      JOIN identity.permissions AS permission
        ON permission.permission_key = p_permission_key
       AND permission.is_active
     WHERE account.account_id = p_account_id
       AND account.is_enabled
       AND account.credential_version = p_credential_version
       AND session.session_id = p_session_id
       AND session.revoked_at_utc IS NULL
       AND session.lease_expires_at_utc > clock_timestamp()
       AND session.last_seen_at_utc > clock_timestamp() - interval '15 minutes'
       AND session.created_at_utc > clock_timestamp() - interval '12 hours'
       AND session.credential_version_at_issue = p_credential_version
     FOR SHARE OF account, session, permission;

    RETURN FOUND;
END;
$function$;

ALTER FUNCTION identity.has_live_product_owner_permission(uuid, uuid, bigint, text)
    OWNER TO mdgsm_schema_owner;
REVOKE ALL ON FUNCTION identity.has_live_product_owner_permission(uuid, uuid, bigint, text) FROM PUBLIC;

COMMENT ON FUNCTION identity.has_live_product_owner_permission(uuid, uuid, bigint, text) IS
    'IdentityAccess-owned SECURITY DEFINER evaluator for a known ordinary permission of the immutable Product Owner. It locks the Owner binding, Account, exact live Session and active Permission until the caller transaction ends. Runtime receives EXECUTE only.';
