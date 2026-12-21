using System.Data;
using System.Security.Cryptography;
using System.Text.RegularExpressions;
using Npgsql;
using NpgsqlTypes;
using MDGsm.IdentityAccess.Domain;

namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

/// <summary>
/// Immutable payload for the single, fixed O-46 Issue routine.
/// All identifiers, the verifier and the fingerprint must be generated once by
/// the local Setup Service and persisted to the protected Journal before Issue.
/// </summary>
public sealed record O46IssueChallengeRequest(
    Guid InstallationId,
    Guid SetupOperationId,
    Guid ChallengeRequestId,
    Guid ChallengeId,
    string LocalSid,
    string Purpose,
    byte[] Verifier,
    byte[] RequestFingerprint)
{
    public void Validate()
    {
        if (InstallationId == Guid.Empty || SetupOperationId == Guid.Empty ||
            ChallengeRequestId == Guid.Empty || ChallengeId == Guid.Empty)
            throw new ArgumentException("O-46 Issue identifiers must be non-empty.");
        O46PostgresRoutineExecutor.ValidateSid(LocalSid);
        O46PostgresRoutineExecutor.ValidatePurpose(Purpose);
        O46PostgresRoutineExecutor.ValidateDigest(Verifier, nameof(Verifier));
        O46PostgresRoutineExecutor.ValidateDigest(RequestFingerprint, nameof(RequestFingerprint));
        var expectedFingerprint = O46RequestFingerprint.CreateIssue(
            InstallationId, SetupOperationId, ChallengeRequestId, ChallengeId, LocalSid,
            Purpose, Verifier, O46JournalPayload.CurrentContractVersion);
        if (!O46RequestFingerprint.Matches(RequestFingerprint, expectedFingerprint))
            throw new ArgumentException("The Issue fingerprint does not match the fixed Issue request inputs.", nameof(RequestFingerprint));
    }
}

/// <summary>
/// Immutable payload for the single, fixed O-46 Claim routine.
/// Normal claims carry the one-time raw challenge. Cold recovery uses a null
/// RawChallenge marker; the routine can only reconcile or revoke, never create
/// an Owner, when that marker is supplied. Neither form is persisted in Journal.
/// </summary>
public sealed record O46ClaimOwnerRequest(
    Guid InstallationId,
    Guid SetupOperationId,
    Guid ChallengeId,
    string LocalSid,
    string Purpose,
    byte[]? RawChallenge,
    Guid AccountId,
    string Username,
    string PasswordHash,
    string DisplayName,
    string PhoneE164,
    byte[] RequestFingerprint)
{
    public void Validate()
    {
        if (InstallationId == Guid.Empty || SetupOperationId == Guid.Empty ||
            ChallengeId == Guid.Empty || AccountId == Guid.Empty)
            throw new ArgumentException("O-46 Claim identifiers must be non-empty.");
        O46PostgresRoutineExecutor.ValidateSid(LocalSid);
        O46PostgresRoutineExecutor.ValidatePurpose(Purpose);
        if (RawChallenge is not null)
            O46PostgresRoutineExecutor.ValidateDigest(RawChallenge, nameof(RawChallenge));
        O46PostgresRoutineExecutor.ValidateDigest(RequestFingerprint, nameof(RequestFingerprint));
        if (string.IsNullOrWhiteSpace(Username) ||
            string.IsNullOrWhiteSpace(PasswordHash) ||
            string.IsNullOrWhiteSpace(DisplayName) ||
            !IranianMobileNumberPolicy.IsCanonicalE164(PhoneE164))
            throw new ArgumentException("O-46 Claim profile and final password hash must be complete.");
        var expectedFingerprint = O46RequestFingerprint.CreateClaim(
            InstallationId, SetupOperationId, AccountId, Username, DisplayName, PhoneE164,
            PasswordHash, O46JournalPayload.CurrentPasswordHashVersion);
        if (!O46RequestFingerprint.Matches(RequestFingerprint, expectedFingerprint))
            throw new ArgumentException("The Claim fingerprint does not match the complete fixed Claim request inputs.", nameof(RequestFingerprint));
    }
}

public sealed record O46IssueChallengeResult(
    string Outcome,
    Guid ChallengeId,
    DateTime ExpiresAtUtc);

public sealed record O46ClaimOwnerResult(
    string Outcome,
    Guid AccountId,
    Guid? ReceiptId)
{
    /// <summary>
    /// Exact SHA-256 request fingerprint passed to the fixed PostgreSQL Claim
    /// routine. This is safe receipt evidence; it never contains credentials.
    /// </summary>
    public string? PayloadFingerprint { get; init; }
}

/// <summary>
/// Signals that a routine result may have committed but the client did not
/// receive a definitive COMMIT acknowledgement or could not prove that the
/// connection's transaction-local role had reset. The caller must retry the
/// exact same persisted request/fingerprint; it must not regenerate payload.
/// </summary>
public sealed class O46CommitOutcomeUnknownException(string message, Exception? inner = null)
    : InvalidOperationException(message, inner);

/// <summary>
/// Dedicated Npgsql pool and two fixed O-46 calls. This executor is deliberately
/// not registered in the API host and has no HTTP/worker entry point. The caller
/// must construct it only inside the separately authorized local Bootstrap
/// component, after the protected Journal has been durably published and
/// verified. The dedicated data source prevents reuse of the general API pool.
/// </summary>
public sealed class O46PostgresRoutineExecutor : IAsyncDisposable, IO46OwnerBootstrapRoutinePort
{
    public const string ApiLogin = "mdgsm_api_runtime";
    public const string ExecutorRole = "mdgsm_bootstrap_executor";
    public const string FunctionOwnerRole = "mdgsm_identity_bootstrap_fn_owner";
    public const string SchemaName = "identity_bootstrap";
    public const string BootstrapPurpose = "OWNER_BOOTSTRAP";

    private const string IssueFunction =
        "identity_bootstrap.issue_initial_owner_challenge_v1";
    private const string ClaimFunction =
        "identity_bootstrap.claim_initial_product_owner_v1";

    private const string IssueSql = """
        SELECT outcome, challenge_id, expires_at_utc
        FROM identity_bootstrap.issue_initial_owner_challenge_v1(
            @p_installation_id, @p_setup_operation_id, @p_challenge_request_id,
            @p_challenge_id, @p_local_sid, @p_purpose, @p_verifier,
            @p_request_fingerprint)
        """;

    private const string ClaimSql = """
        SELECT outcome, account_id, receipt_id
        FROM identity_bootstrap.claim_initial_product_owner_v1(
            @p_installation_id, @p_setup_operation_id, @p_challenge_id,
            @p_local_sid, @p_purpose, @p_challenge_digest, @p_account_id,
            @p_username, @p_password_hash, @p_display_name, @p_phone_e164,
            @p_request_fingerprint)
        """;

    private const string PreRoleProofSql = """
        SELECT
            session_user::text,
            current_user::text,
            current_setting('transaction_isolation'),
            pg_catalog.pg_has_role(session_user, 'mdgsm_bootstrap_executor', 'SET'),
            pg_catalog.pg_has_role(session_user, 'mdgsm_bootstrap_executor', 'USAGE'),
            (
                SELECT pg_catalog.has_schema_privilege(session_user, n.oid, 'USAGE')
                FROM pg_catalog.pg_namespace n
                WHERE n.nspname = 'identity_bootstrap'
            ),
            (
                SELECT
                    count(*) = 2
                    AND count(*) FILTER (
                        WHERE p.proname = 'issue_initial_owner_challenge_v1'
                          AND pg_catalog.oidvectortypes(p.proargtypes) =
                              'uuid, uuid, uuid, uuid, text, text, bytea, bytea'
                    ) = 1
                    AND count(*) FILTER (
                        WHERE p.proname = 'claim_initial_product_owner_v1'
                          AND pg_catalog.oidvectortypes(p.proargtypes) =
                              'uuid, uuid, uuid, text, text, bytea, uuid, text, text, text, text, bytea'
                    ) = 1
                    AND bool_and(pg_catalog.pg_get_userbyid(p.proowner) =
                                 'mdgsm_identity_bootstrap_fn_owner')
                    AND bool_and(p.prokind = 'f')
                    AND bool_and(p.provolatile = 'v' AND p.prosecdef)
                    AND bool_and(
                        'search_path=pg_catalog, pg_temp' =
                        ANY(COALESCE(p.proconfig, ARRAY[]::text[]))
                    )
                    AND bool_and(
                        NOT pg_catalog.has_function_privilege(
                            'mdgsm_api_runtime', p.oid, 'EXECUTE')
                    )
                    AND bool_and(
                        pg_catalog.has_function_privilege(
                            'mdgsm_bootstrap_executor', p.oid, 'EXECUTE')
                    )
                    AND NOT EXISTS (
                        SELECT 1
                        FROM pg_catalog.pg_proc x
                        JOIN pg_catalog.pg_namespace xn ON xn.oid = x.pronamespace
                        CROSS JOIN LATERAL pg_catalog.aclexplode(
                            COALESCE(x.proacl, pg_catalog.acldefault('f', x.proowner))
                        ) a
                        WHERE xn.nspname = 'identity_bootstrap'
                          AND (
                            a.privilege_type <> 'EXECUTE'
                            OR (a.grantee <> x.proowner AND a.grantee <>
                                (SELECT oid FROM pg_catalog.pg_roles
                                 WHERE rolname = 'mdgsm_bootstrap_executor'))
                            OR (a.grantee = (SELECT oid FROM pg_catalog.pg_roles
                                             WHERE rolname = 'mdgsm_bootstrap_executor')
                                AND a.is_grantable)
                          )
                    )
                FROM pg_catalog.pg_proc p
                JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
                WHERE n.nspname = 'identity_bootstrap'
            ),
            (
                SELECT
                    count(*) = 2
                    AND count(*) FILTER (
                        WHERE granted.rolname = 'mdgsm_runtime'
                          AND m.inherit_option AND NOT m.set_option AND NOT m.admin_option
                    ) = 1
                    AND count(*) FILTER (
                        WHERE granted.rolname = 'mdgsm_bootstrap_executor'
                          AND NOT m.inherit_option AND m.set_option AND NOT m.admin_option
                    ) = 1
                FROM pg_catalog.pg_auth_members m
                JOIN pg_catalog.pg_roles member ON member.oid = m.member
                JOIN pg_catalog.pg_roles granted ON granted.oid = m.roleid
                WHERE member.rolname = 'mdgsm_api_runtime'
            ),
            (
                SELECT
                    NOT r.rolcanlogin AND NOT r.rolsuper AND
                    NOT r.rolcreatedb AND NOT r.rolcreaterole AND
                    NOT r.rolreplication AND NOT r.rolbypassrls AND NOT r.rolinherit
                FROM pg_catalog.pg_roles r
                WHERE r.rolname = 'mdgsm_bootstrap_executor'
            ),
            (
                SELECT
                    NOT r.rolcanlogin AND NOT r.rolsuper AND
                    NOT r.rolcreatedb AND NOT r.rolcreaterole AND
                    NOT r.rolreplication AND NOT r.rolbypassrls AND NOT r.rolinherit
                FROM pg_catalog.pg_roles r
                WHERE r.rolname = 'mdgsm_identity_bootstrap_fn_owner'
            ),
            (
                SELECT pg_catalog.pg_get_userbyid(n.nspowner) =
                       'mdgsm_identity_bootstrap_fn_owner'
                       AND pg_catalog.has_schema_privilege(
                           'mdgsm_bootstrap_executor', n.oid, 'USAGE')
                       AND NOT pg_catalog.has_schema_privilege(
                           'mdgsm_bootstrap_executor', n.oid, 'CREATE')
                       AND NOT pg_catalog.has_schema_privilege(
                           'mdgsm_api_runtime', n.oid, 'USAGE')
                       AND NOT pg_catalog.has_schema_privilege(
                           'mdgsm_runtime', n.oid, 'USAGE')
                FROM pg_catalog.pg_namespace n
                WHERE n.nspname = 'identity_bootstrap'
            ),
            (
                SELECT NOT EXISTS (
                    SELECT 1
                    FROM pg_catalog.pg_class c
                    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
                    WHERE n.nspname IN ('identity_bootstrap','identity')
                      AND c.relkind IN ('r','p','v','m','f')
                      AND (
                        pg_catalog.has_table_privilege(
                            'mdgsm_bootstrap_executor', c.oid, 'SELECT') OR
                        pg_catalog.has_table_privilege(
                            'mdgsm_bootstrap_executor', c.oid, 'INSERT') OR
                        pg_catalog.has_table_privilege(
                            'mdgsm_bootstrap_executor', c.oid, 'UPDATE') OR
                        pg_catalog.has_table_privilege(
                            'mdgsm_bootstrap_executor', c.oid, 'DELETE') OR
                        pg_catalog.has_table_privilege(
                            'mdgsm_bootstrap_executor', c.oid, 'TRUNCATE') OR
                        pg_catalog.has_table_privilege(
                            'mdgsm_bootstrap_executor', c.oid, 'REFERENCES') OR
                        pg_catalog.has_table_privilege(
                            'mdgsm_bootstrap_executor', c.oid, 'TRIGGER') OR
                        pg_catalog.has_table_privilege(
                            'mdgsm_bootstrap_executor', c.oid, 'MAINTAIN') OR
                        pg_catalog.has_any_column_privilege(
                            'mdgsm_bootstrap_executor', c.oid, 'SELECT') OR
                        pg_catalog.has_any_column_privilege(
                            'mdgsm_bootstrap_executor', c.oid, 'INSERT') OR
                        pg_catalog.has_any_column_privilege(
                            'mdgsm_bootstrap_executor', c.oid, 'UPDATE') OR
                        pg_catalog.has_any_column_privilege(
                            'mdgsm_bootstrap_executor', c.oid, 'REFERENCES')
                      )
                )
            ),
            (
                SELECT NOT EXISTS (
                    SELECT 1
                    FROM pg_catalog.pg_class c
                    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
                    WHERE n.nspname IN ('identity_bootstrap','identity') AND c.relkind = 'S'
                      AND (
                        pg_catalog.has_sequence_privilege(
                            'mdgsm_bootstrap_executor', c.oid, 'USAGE') OR
                        pg_catalog.has_sequence_privilege(
                            'mdgsm_bootstrap_executor', c.oid, 'SELECT') OR
                        pg_catalog.has_sequence_privilege(
                            'mdgsm_bootstrap_executor', c.oid, 'UPDATE')
                      )
                )
            ),
            (
                SELECT NOT EXISTS (
                    SELECT 1
                    FROM pg_catalog.pg_namespace n
                    CROSS JOIN LATERAL pg_catalog.aclexplode(
                        COALESCE(n.nspacl, pg_catalog.acldefault('n', n.nspowner))
                    ) a
                    WHERE n.nspname = 'identity_bootstrap'
                      AND (
                        a.grantee = 0 OR
                        (a.grantee <> n.nspowner AND a.grantee <>
                            (SELECT oid FROM pg_catalog.pg_roles
                             WHERE rolname = 'mdgsm_bootstrap_executor')) OR
                        (a.grantee = (SELECT oid FROM pg_catalog.pg_roles
                                      WHERE rolname = 'mdgsm_bootstrap_executor')
                         AND (a.privilege_type <> 'USAGE' OR a.is_grantable)) OR
                        (a.grantee = n.nspowner
                         AND (a.privilege_type NOT IN ('USAGE','CREATE') OR a.is_grantable))
                      )
                )
            ),
            (
                SELECT
                    NOT EXISTS (
                        SELECT 1
                        FROM pg_catalog.pg_auth_members m
                        JOIN pg_catalog.pg_roles member ON member.oid = m.member
                        WHERE member.rolname IN (
                            'mdgsm_bootstrap_executor', 'mdgsm_identity_bootstrap_fn_owner', 'mdgsm_runtime')
                    )
                    AND NOT EXISTS (
                        SELECT 1
                        FROM pg_catalog.pg_auth_members m
                        JOIN pg_catalog.pg_roles granted ON granted.oid = m.roleid
                        JOIN pg_catalog.pg_roles member ON member.oid = m.member
                        WHERE granted.rolname IN ('mdgsm_bootstrap_executor','mdgsm_identity_bootstrap_fn_owner','mdgsm_runtime')
                          AND member.rolname <> 'mdgsm_api_runtime'
                    )
                    AND NOT EXISTS (
                        SELECT 1
                        FROM pg_catalog.pg_auth_members m
                        JOIN pg_catalog.pg_roles granted ON granted.oid = m.roleid
                        WHERE granted.rolname = 'mdgsm_api_runtime'
                    )
                    AND NOT EXISTS (
                        SELECT 1
                        FROM pg_catalog.pg_auth_members m
                        JOIN pg_catalog.pg_roles granted ON granted.oid = m.roleid
                        WHERE granted.rolname = 'mdgsm_identity_bootstrap_fn_owner'
                    )
            ),
            (
                SELECT NOT EXISTS (
                    SELECT 1
                    FROM pg_catalog.pg_default_acl d
                    WHERE d.defaclrole IN (
                        SELECT oid FROM pg_catalog.pg_roles
                        WHERE rolname IN (
                            'mdgsm_identity_bootstrap_fn_owner',
                            'mdgsm_bootstrap_executor')
                    )
                    AND (
                        d.defaclnamespace = 0 OR
                        d.defaclnamespace = (
                            SELECT oid FROM pg_catalog.pg_namespace
                            WHERE nspname = 'identity_bootstrap')
                    )
                )
            )
            , (
                SELECT COALESCE(
                    pg_catalog.string_agg(
                        p.proname || '[identity=' ||
                        pg_catalog.oidvectortypes(p.proargtypes) ||
                        '; types=' || pg_catalog.oidvectortypes(p.proargtypes) ||
                        '; owner=' || pg_catalog.pg_get_userbyid(p.proowner) ||
                        '; volatile=' || p.provolatile::text ||
                        '; security_definer=' || p.prosecdef::text ||
                        '; config=' || COALESCE(p.proconfig::text, '[]') ||
                        '; api_exec=' || pg_catalog.has_function_privilege(
                            'mdgsm_api_runtime', p.oid, 'EXECUTE')::text ||
                        '; executor_exec=' || pg_catalog.has_function_privilege(
                            'mdgsm_bootstrap_executor', p.oid, 'EXECUTE')::text ||
                        '; public_exec=' || EXISTS (
                            SELECT 1
                            FROM pg_catalog.aclexplode(
                                COALESCE(p.proacl, pg_catalog.acldefault('f', p.proowner))
                            ) a
                            WHERE a.grantee=0 AND a.privilege_type='EXECUTE'
                        )::text || ']',
                        ' || ' ORDER BY p.proname
                    ), '<none>'
                )
                FROM pg_catalog.pg_proc p
                JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
                WHERE n.nspname='identity_bootstrap'
            ),
            (
                SELECT
                    r.rolcanlogin AND NOT r.rolsuper AND
                    NOT r.rolcreatedb AND NOT r.rolcreaterole AND
                    NOT r.rolreplication AND NOT r.rolbypassrls AND r.rolinherit
                FROM pg_catalog.pg_roles r
                WHERE r.rolname = 'mdgsm_api_runtime'
            ),
            (
                SELECT
                    NOT r.rolcanlogin AND NOT r.rolsuper AND
                    NOT r.rolcreatedb AND NOT r.rolcreaterole AND
                    NOT r.rolreplication AND NOT r.rolbypassrls AND NOT r.rolinherit
                FROM pg_catalog.pg_roles r
                WHERE r.rolname = 'mdgsm_runtime'
            ),
            current_database()::text,
            current_setting('server_version_num')::integer,
            COALESCE(pg_catalog.host(pg_catalog.inet_server_addr()), ''),
            pg_catalog.inet_server_port(),
            COALESCE(
                pg_catalog.host(pg_catalog.inet_server_addr()) IN ('127.0.0.1','::1'),
                false
            ),
            COALESCE(
                pg_catalog.shobj_description(
                    (SELECT oid FROM pg_catalog.pg_database WHERE datname=current_database()),
                    'pg_database'
                ) = 'MDGSM_DISPOSABLE_TEST_DB',
                false
            )
        """;

    private const string ExecutorContextProofSql = """
        SELECT
            session_user::text,
            current_user::text,
            current_setting('transaction_isolation'),
            pg_catalog.has_schema_privilege(
                current_user, 'identity_bootstrap', 'USAGE'),
            NOT pg_catalog.has_schema_privilege(
                current_user, 'identity_bootstrap', 'CREATE'),
            NOT pg_catalog.has_schema_privilege(
                current_user, 'identity', 'USAGE'),
            NOT pg_catalog.pg_has_role(
                current_user, 'mdgsm_runtime', 'USAGE')
        """;

    private const string ResetProofSql = """
        SELECT session_user::text, current_user::text
        """;

    private readonly NpgsqlDataSource _dataSource;
    private readonly int _expectedPort;
    private readonly bool _allowMarkedDisposableServerForTesting;
    private readonly SemaphoreSlim _operationGate = new(1, 1);
    private int _disposed;

    private O46PostgresRoutineExecutor(
        NpgsqlDataSource dataSource,
        int expectedPort,
        bool allowMarkedDisposableServerForTesting)
    {
        _dataSource = dataSource;
        _expectedPort = expectedPort;
        _allowMarkedDisposableServerForTesting = allowMarkedDisposableServerForTesting;
    }

    /// <summary>
    /// Creates a new, independent pool reserved for O-46. Do not pass an
    /// existing application NpgsqlDataSource. Only the server-owned API LOGIN
    /// connection string may be supplied; no caller-controlled DSN is accepted.
    /// </summary>
    public static O46PostgresRoutineExecutor CreateDedicated(string connectionString)
        => CreateDedicatedCore(connectionString, allowMarkedDisposableServerForTesting: false);

    // The test assembly alone receives access to this factory. A non-loopback
    // PostgreSQL service is accepted only when its current database carries the
    // explicit disposable marker; the production factory can never opt in.
    internal static O46PostgresRoutineExecutor CreateDedicatedForDisposableTests(
        string connectionString,
        int? expectedServerPort = null)
        => CreateDedicatedCore(
            connectionString,
            allowMarkedDisposableServerForTesting: true,
            expectedServerPort: expectedServerPort);

    private static O46PostgresRoutineExecutor CreateDedicatedCore(
        string connectionString,
        bool allowMarkedDisposableServerForTesting,
        int? expectedServerPort = null)
    {
        if (string.IsNullOrWhiteSpace(connectionString))
            throw new ArgumentException("The server-owned O-46 connection string is required.", nameof(connectionString));

        var settings = new NpgsqlConnectionStringBuilder(connectionString);
        if (!string.Equals(settings.Host, "127.0.0.1", StringComparison.Ordinal) ||
            !string.Equals(settings.Database, "mdgsm", StringComparison.Ordinal) ||
            !string.Equals(settings.Username, ApiLogin, StringComparison.Ordinal) ||
            !settings.Pooling)
        {
            throw new ArgumentException(
                "O-46 requires its own pooled connection string for mdgsm_api_runtime on the local mdgsm database.",
                nameof(connectionString));
        }

        if (expectedServerPort is < 1 or > 65535)
            throw new ArgumentOutOfRangeException(nameof(expectedServerPort));

        settings.ApplicationName = "MDGsm.O46.Bootstrap";
        settings.MaxPoolSize = 1;
        settings.MinPoolSize = 0;
        settings.Timeout = 15;
        settings.CommandTimeout = 30;

        var source = NpgsqlDataSource.Create(settings.ConnectionString);
        return new O46PostgresRoutineExecutor(
            source,
            expectedServerPort ?? settings.Port,
            allowMarkedDisposableServerForTesting);
    }

    public async Task<O46IssueChallengeResult> IssueAsync(
        O46IssueChallengeRequest request,
        CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(request);
        request.Validate();

        var verifier = request.Verifier.ToArray();
        var fingerprint = request.RequestFingerprint.ToArray();
        try
        {
            return await ExecuteInDedicatedTransactionAsync(async (connection, transaction, token) =>
        {
            await using var command = new NpgsqlCommand(IssueSql, connection, transaction)
            {
                CommandTimeout = 30
            };
            command.Parameters.Add(new NpgsqlParameter("p_installation_id", NpgsqlDbType.Uuid)
                { Value = request.InstallationId });
            command.Parameters.Add(new NpgsqlParameter("p_setup_operation_id", NpgsqlDbType.Uuid)
                { Value = request.SetupOperationId });
            command.Parameters.Add(new NpgsqlParameter("p_challenge_request_id", NpgsqlDbType.Uuid)
                { Value = request.ChallengeRequestId });
            command.Parameters.Add(new NpgsqlParameter("p_challenge_id", NpgsqlDbType.Uuid)
                { Value = request.ChallengeId });
            command.Parameters.Add(new NpgsqlParameter("p_local_sid", NpgsqlDbType.Text)
                { Value = request.LocalSid });
            command.Parameters.Add(new NpgsqlParameter("p_purpose", NpgsqlDbType.Text)
                { Value = request.Purpose });
            command.Parameters.Add(new NpgsqlParameter("p_verifier", NpgsqlDbType.Bytea)
                { Value = verifier });
            command.Parameters.Add(new NpgsqlParameter("p_request_fingerprint", NpgsqlDbType.Bytea)
                { Value = fingerprint });

            await using var reader = await command.ExecuteReaderAsync(token);
            if (!await reader.ReadAsync(token))
                throw new InvalidOperationException("The O-46 Issue routine returned no result row.");

            var outcome = reader.GetString(0);
            var challengeId = reader.GetGuid(1);
            var expiresAt = reader.GetDateTime(2);
            if (await reader.ReadAsync(token))
                throw new InvalidOperationException("The O-46 Issue routine returned more than one result row.");
            if (string.IsNullOrWhiteSpace(outcome) || challengeId == Guid.Empty)
                throw new InvalidOperationException("The O-46 Issue routine returned an invalid result.");

            return new O46IssueChallengeResult(
                outcome,
                challengeId,
                expiresAt.Kind == DateTimeKind.Utc ? expiresAt : DateTime.SpecifyKind(expiresAt, DateTimeKind.Utc));
            }, cancellationToken);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(verifier);
            CryptographicOperations.ZeroMemory(fingerprint);
        }
    }

    public async Task<O46ClaimOwnerResult> ClaimAsync(
        O46ClaimOwnerRequest request,
        CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(request);
        request.Validate();

        var rawChallenge = request.RawChallenge?.ToArray();
        var challengeDigest = rawChallenge is null ? null : SHA256.HashData(rawChallenge);
        var fingerprint = request.RequestFingerprint.ToArray();
        try
        {
            return await ExecuteInDedicatedTransactionAsync(async (connection, transaction, token) =>
        {
            await using var command = new NpgsqlCommand(ClaimSql, connection, transaction)
            {
                CommandTimeout = 30
            };
            command.Parameters.Add(new NpgsqlParameter("p_installation_id", NpgsqlDbType.Uuid)
                { Value = request.InstallationId });
            command.Parameters.Add(new NpgsqlParameter("p_setup_operation_id", NpgsqlDbType.Uuid)
                { Value = request.SetupOperationId });
            command.Parameters.Add(new NpgsqlParameter("p_challenge_id", NpgsqlDbType.Uuid)
                { Value = request.ChallengeId });
            command.Parameters.Add(new NpgsqlParameter("p_local_sid", NpgsqlDbType.Text)
                { Value = request.LocalSid });
            command.Parameters.Add(new NpgsqlParameter("p_purpose", NpgsqlDbType.Text)
                { Value = request.Purpose });
            command.Parameters.Add(new NpgsqlParameter("p_challenge_digest", NpgsqlDbType.Bytea)
                { Value = (object?)challengeDigest ?? DBNull.Value });
            command.Parameters.Add(new NpgsqlParameter("p_account_id", NpgsqlDbType.Uuid)
                { Value = request.AccountId });
            command.Parameters.Add(new NpgsqlParameter("p_username", NpgsqlDbType.Text)
                { Value = request.Username });
            command.Parameters.Add(new NpgsqlParameter("p_password_hash", NpgsqlDbType.Text)
                { Value = request.PasswordHash });
            command.Parameters.Add(new NpgsqlParameter("p_display_name", NpgsqlDbType.Text)
                { Value = request.DisplayName });
            command.Parameters.Add(new NpgsqlParameter("p_phone_e164", NpgsqlDbType.Text)
                { Value = request.PhoneE164 });
            command.Parameters.Add(new NpgsqlParameter("p_request_fingerprint", NpgsqlDbType.Bytea)
                { Value = fingerprint });

            await using var reader = await command.ExecuteReaderAsync(token);
            if (!await reader.ReadAsync(token))
                throw new InvalidOperationException("The O-46 Claim routine returned no result row.");

            var outcome = reader.GetString(0);
            var accountId = reader.GetGuid(1);
            Guid? receiptId = reader.IsDBNull(2) ? null : reader.GetGuid(2);
            if (await reader.ReadAsync(token))
                throw new InvalidOperationException("The O-46 Claim routine returned more than one result row.");
            var validOutcome = outcome switch
            {
                "CLAIMED_NOW" or "COMMITTED_MATCH" => receiptId is not null && receiptId != Guid.Empty,
                "NOT_COMMITTED_REVOKED" => receiptId is null,
                _ => false
            };
            if (string.IsNullOrWhiteSpace(outcome) || accountId == Guid.Empty || !validOutcome)
                throw new InvalidOperationException("The O-46 Claim routine returned an invalid result.");

            return new O46ClaimOwnerResult(outcome, accountId, receiptId)
            {
                PayloadFingerprint = Convert.ToHexString(fingerprint).ToLowerInvariant()
            };
            }, cancellationToken);
        }
        finally
        {
            if (rawChallenge is not null) CryptographicOperations.ZeroMemory(rawChallenge);
            if (challengeDigest is not null) CryptographicOperations.ZeroMemory(challengeDigest);
            CryptographicOperations.ZeroMemory(fingerprint);
        }
    }

    private async Task<T> ExecuteInDedicatedTransactionAsync<T>(
        Func<NpgsqlConnection, NpgsqlTransaction, CancellationToken, Task<T>> operation,
        CancellationToken cancellationToken)
    {
        ObjectDisposedException.ThrowIf(Volatile.Read(ref _disposed) != 0, this);
        await _operationGate.WaitAsync(cancellationToken);
        if (Volatile.Read(ref _disposed) != 0)
        {
            _operationGate.Release();
            throw new ObjectDisposedException(nameof(O46PostgresRoutineExecutor));
        }

        NpgsqlConnection? connection = null;
        var safeToReturnToPool = false;

        try
        {
            connection = await _dataSource.OpenConnectionAsync(cancellationToken);
            await using var transaction =
                await connection.BeginTransactionAsync(IsolationLevel.ReadCommitted, cancellationToken);

            var commitAttempted = false;
            try
            {
                await AssertPreRoleContextAsync(
                    connection, transaction, _expectedPort,
                    _allowMarkedDisposableServerForTesting, cancellationToken);

                await using (var setRole = new NpgsqlCommand(
                    "SET LOCAL ROLE mdgsm_bootstrap_executor", connection, transaction))
                {
                    await setRole.ExecuteNonQueryAsync(cancellationToken);
                }

                await AssertExecutorContextAsync(connection, transaction, cancellationToken);
                var result = await operation(connection, transaction, cancellationToken);

                // Do not cancel the COMMIT request after a routine may have
                // performed its idempotent state transition. A transport/commit
                // error is still UNKNOWN and must be recovered by exact replay.
                commitAttempted = true;
                try
                {
                    await transaction.CommitAsync(CancellationToken.None);
                }
                catch (Exception exception)
                {
                    DiscardPool(connection);
                    safeToReturnToPool = true;
                    throw new O46CommitOutcomeUnknownException(
                        "The O-46 transaction COMMIT acknowledgement was not received. Retry only the exact persisted request.",
                        exception);
                }

                try
                {
                    await AssertApiIdentityResetAsync(connection, CancellationToken.None);
                    safeToReturnToPool = true;
                    return result;
                }
                catch (Exception exception)
                {
                    DiscardPool(connection);
                    safeToReturnToPool = true;
                    throw new O46CommitOutcomeUnknownException(
                        "The O-46 transaction committed, but the connection identity reset could not be proven. The connection was discarded; retry only the exact persisted request.",
                        exception);
                }
            }
            catch (Exception) when (!commitAttempted)
            {
                try
                {
                    await transaction.RollbackAsync(CancellationToken.None);
                    await AssertApiIdentityResetAsync(connection, CancellationToken.None);
                    safeToReturnToPool = true;
                }
                catch
                {
                    DiscardPool(connection);
                    safeToReturnToPool = true;
                }

                throw;
            }
        }
        finally
        {
            if (connection is not null && !safeToReturnToPool)
                DiscardPool(connection);

            try
            {
                if (connection is not null)
                    await connection.DisposeAsync();
            }
            finally
            {
                _operationGate.Release();
            }
        }
    }

    private static async Task AssertPreRoleContextAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        int expectedPort,
        bool allowMarkedDisposableServerForTesting,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand(PreRoleProofSql, connection, transaction);
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            throw new InvalidOperationException("O-46 database identity preflight returned no row.");

        bool Flag(int ordinal) => !reader.IsDBNull(ordinal) && reader.GetBoolean(ordinal);
        var checks = new (string Name, bool Passed)[]
        {
            ("session_user_is_api_login", reader.GetString(0) == ApiLogin),
            ("current_user_is_api_login", reader.GetString(1) == ApiLogin),
            ("transaction_is_read_committed", reader.GetString(2) == "read committed"),
            ("executor_set_capability_present", Flag(3)),
            ("executor_privileges_not_inherited", !Flag(4)),
            ("api_has_no_direct_schema_usage", !Flag(5)),
            ("exact_two_routines_and_function_acls", Flag(6)),
            ("api_membership_edges_exact", Flag(7)),
            ("executor_role_attributes_exact", Flag(8)),
            ("function_owner_role_attributes_exact", Flag(9)),
            ("schema_owner_and_effective_rights_exact", Flag(10)),
            ("executor_has_no_relation_or_column_privileges", Flag(11)),
            ("executor_has_no_sequence_privileges", Flag(12)),
            ("schema_acl_exact", Flag(13)),
            ("role_membership_graph_exact", Flag(14)),
            ("function_owner_default_acl_clean", Flag(15)),
            ("api_login_role_attributes_exact", Flag(17)),
            ("runtime_group_role_attributes_exact", Flag(18)),
            ("database_is_mdgsm", reader.GetString(19) == "mdgsm"),
            ("postgresql_major_version_is_18", reader.GetInt32(20) is >= 180000 and < 190000),
            ("server_address_is_a_valid_ip", System.Net.IPAddress.TryParse(reader.GetString(21), out _)),
            ("server_port_matches_connection_string", reader.GetInt32(22) == expectedPort),
            ("database_server_is_loopback_or_marked_disposable_for_tests",
                Flag(23) || (allowMarkedDisposableServerForTesting && Flag(24)))
        };

        var failedChecks = checks.Where(check => !check.Passed).Select(check => check.Name).ToArray();
        if (failedChecks.Length > 0)
        {
            var routineDiagnostics = reader.GetString(16);
            throw new UnauthorizedAccessException(
                "O-46 database preflight failed closed: " + string.Join(", ", failedChecks) +
                (failedChecks.Contains("exact_two_routines_and_function_acls")
                    ? "; routine metadata: " + routineDiagnostics
                    : string.Empty));
        }
    }

    private static async Task AssertExecutorContextAsync(
        NpgsqlConnection connection,
        NpgsqlTransaction transaction,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand(ExecutorContextProofSql, connection, transaction);
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken) ||
            reader.GetString(0) != ApiLogin ||
            reader.GetString(1) != ExecutorRole ||
            reader.GetString(2) != "read committed" ||
            !reader.GetBoolean(3) ||
            !reader.GetBoolean(4) ||
            !reader.GetBoolean(5) ||
            !reader.GetBoolean(6))
        {
            throw new UnauthorizedAccessException(
                "The transaction-local O-46 Executor role switch did not establish the exact session/current identity and USAGE-only schema boundary.");
        }
    }

    private static async Task AssertApiIdentityResetAsync(
        NpgsqlConnection connection,
        CancellationToken cancellationToken)
    {
        await using var command = new NpgsqlCommand(ResetProofSql, connection);
        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken) ||
            reader.GetString(0) != ApiLogin ||
            reader.GetString(1) != ApiLogin)
        {
            throw new InvalidOperationException(
                "The O-46 dedicated connection did not return to the authenticated API identity after transaction completion.");
        }
    }

    private static void DiscardPool(NpgsqlConnection connection)
    {
        try
        {
            NpgsqlConnection.ClearPool(connection);
        }
        catch
        {
            // A pool-reset failure is already a fail-closed condition. The
            // connection is still disposed in the enclosing finally block.
        }
    }

    internal static void ValidateSid(string sid)
    {
        if (string.IsNullOrWhiteSpace(sid) ||
            !Regex.IsMatch(sid, @"^S-1-(?:\d+-)+\d+$", RegexOptions.CultureInvariant))
        {
            throw new ArgumentException("The server-captured Windows SID is invalid.");
        }
    }

    internal static void ValidatePurpose(string purpose)
    {
        if (!string.Equals(purpose, BootstrapPurpose, StringComparison.Ordinal))
            throw new ArgumentException("The O-46 request purpose is not the fixed OWNER_BOOTSTRAP purpose.");
    }

    internal static void ValidateDigest(byte[] digest, string parameterName)
    {
        ArgumentNullException.ThrowIfNull(digest, parameterName);
        if (digest.Length != 32)
            throw new ArgumentException("O-46 challenge/verifier and request-fingerprint values must be exactly 32 bytes.", parameterName);
    }

    public async ValueTask DisposeAsync()
    {
        if (Interlocked.Exchange(ref _disposed, 1) != 0)
            return;

        await _operationGate.WaitAsync();
        try
        {
            await _dataSource.DisposeAsync();
        }
        finally
        {
            _operationGate.Release();
        }
    }
}
