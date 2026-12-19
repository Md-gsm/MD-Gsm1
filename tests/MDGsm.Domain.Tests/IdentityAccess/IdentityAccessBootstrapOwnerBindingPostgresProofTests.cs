using System;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
using MDGsm.IdentityAccess.Application;
using MDGsm.IdentityAccess.Contracts;
using MDGsm.Infrastructure.IdentityAccess;
using MDGsm.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;
using Npgsql;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

/// <summary>
/// Disposable PostgreSQL proof for the pre-login owner-binding evidence contract.
/// Test-only relations and roles are created and removed in a database carrying the
/// explicit IdentityAccessBootstrapTestConnectionString marker. The exact production
/// Migration 0031 function is applied under a restricted test owner role; the caller
/// proves it can execute through a separate Runtime role with no direct O-46 table ACLs.
/// </summary>
[Collection("IdentityAccessPostgres")]
public sealed class IdentityAccessBootstrapOwnerBindingPostgresProofTests
{
    [Fact]
    [Trait("Category", "Integration")]
    public async Task Bootstrap_binding_requires_matching_claim_and_challenge_and_locks_all_evidence_until_transaction_end()
    {
        var connectionString = await OpenMarkedDisposableDatabaseAsync();
        var ownerAccountId = Guid.CreateVersion7();
        var incompleteAccountId = Guid.CreateVersion7();
        var installationId = Guid.CreateVersion7();
        var setupOperationId = Guid.CreateVersion7();
        var incompleteInstallationId = Guid.CreateVersion7();
        var incompleteSetupOperationId = Guid.CreateVersion7();
        var challengeId = Guid.CreateVersion7();
        var sessionId = Guid.CreateVersion7();
        var clientInstanceId = Guid.CreateVersion7();
        var sessionTokenDigest = System.Security.Cryptography.SHA256.HashData(Guid.NewGuid().ToByteArray());
        var permissionId = Guid.Empty;
        var permissionCreated = false;
        var token = Guid.NewGuid().ToString("N");
        // Migration 0031 deliberately pins SECURITY DEFINER ownership to the
        // product's canonical schema owner. Apply the exact production migration
        // under this role rather than a random test-only owner.
        const string functionOwnerRole = "mdgsm_schema_owner";
        var runtimeRole = "mdgsm_owner_reader_runtime_" + token[..12];

        var options = new DbContextOptionsBuilder<MdGsmDbContext>()
            .UseNpgsql(connectionString)
            .Options;
        await using (var context = new MdGsmDbContext(options))
            await context.Database.EnsureCreatedAsync();

        await CreateTestRelationsAsync(connectionString, functionOwnerRole, runtimeRole);
        try
        {
            await InsertAccountAsync(connectionString, ownerAccountId, "ownerproof" + token);
            await InsertAccountAsync(connectionString, incompleteAccountId, "incompleteproof" + token);
            await InsertBindingAsync(connectionString, installationId, ownerAccountId, setupOperationId);
            await InsertBindingAsync(connectionString, incompleteInstallationId, incompleteAccountId, incompleteSetupOperationId);
            var expectedClaimFingerprint = await InsertConsumedChallengeAndClaimAsync(
                connectionString, installationId, ownerAccountId, setupOperationId, challengeId);

            await using (var permissionConnection = new NpgsqlConnection(connectionString))
            {
                await permissionConnection.OpenAsync();
                await using (var lookup = new NpgsqlCommand(
                    "SELECT permission_id FROM identity.permissions WHERE permission_key = 'reports.read';",
                    permissionConnection))
                {
                    var existing = await lookup.ExecuteScalarAsync();
                    if (existing is Guid existingId)
                    {
                        permissionId = existingId;
                    }
                    else
                    {
                        permissionId = Guid.CreateVersion7();
                        permissionCreated = true;
                        await using var insert = new NpgsqlCommand("""
                            INSERT INTO identity.permissions
                                (permission_id, permission_key, display_name, risk_level, is_active)
                            VALUES (@permission_id, 'reports.read', 'Owner reader proof permission', 'standard', true);
                            """, permissionConnection);
                        insert.Parameters.AddWithValue("permission_id", permissionId);
                        await insert.ExecuteNonQueryAsync();
                    }
                }
            }

            await using (var sessionConnection = new NpgsqlConnection(connectionString))
            {
                await sessionConnection.OpenAsync();
                await using var insertSession = new NpgsqlCommand("""
                    INSERT INTO identity.sessions
                        (session_id, account_id, token_digest, created_at_utc, last_seen_at_utc,
                         lease_expires_at_utc, credential_version_at_issue, client_instance_id)
                    VALUES
                        (@session_id, @account_id, @token_digest, clock_timestamp(), clock_timestamp(),
                         clock_timestamp() + interval '5 minutes', 1, @client_instance_id);
                    """, sessionConnection);
                insertSession.Parameters.AddWithValue("session_id", sessionId);
                insertSession.Parameters.AddWithValue("account_id", ownerAccountId);
                insertSession.Parameters.AddWithValue("token_digest", sessionTokenDigest);
                insertSession.Parameters.AddWithValue("client_instance_id", clientInstanceId);
                await insertSession.ExecuteNonQueryAsync();
            }

            var adapter = new IdentityAccessAuthorizationContractAdapter(
                new TestPrincipalAccessor(), new TestAuthorizationStore());

            await using var connection = new NpgsqlConnection(connectionString);
            await connection.OpenAsync();
            await using (var setRuntimeRole = new NpgsqlCommand(
                "SET ROLE " + QuoteIdentifier(runtimeRole) + ";", connection))
                await setRuntimeRole.ExecuteNonQueryAsync();

            var runtimeConnectionBuilder = new NpgsqlConnectionStringBuilder(connectionString)
            {
                Options = "-c role=" + runtimeRole
            };
            await using var runtimeDataSource = NpgsqlDataSource.Create(runtimeConnectionBuilder.ConnectionString);
            await using (var runtimeRoleConnection = await runtimeDataSource.OpenConnectionAsync())
            await using (var currentUserCommand = new NpgsqlCommand("SELECT current_user;", runtimeRoleConnection))
            {
                Assert.Equal(runtimeRole, (string?)await currentUserCommand.ExecuteScalarAsync());
            }

            var runtimeOwnerLookup = new PostgresProductOwnerBindingLookup(runtimeDataSource);
            var runtimeDbOptions = new DbContextOptionsBuilder<MdGsmDbContext>()
                .UseNpgsql(runtimeDataSource)
                .Options;
            await using var runtimeDb = new MdGsmDbContext(runtimeDbOptions);
            var runtimeAuthorizationStore = new PostgresIdentityAccessStores(runtimeDb);

            await using (var privileges = new NpgsqlCommand("""
                SELECT
                    has_function_privilege(current_user,
                        'identity.resolve_initial_owner_binding_evidence(uuid, uuid)', 'EXECUTE'),
                    has_function_privilege(current_user,
                        'identity.is_product_owner_account(uuid)', 'EXECUTE'),
                    has_function_privilege(current_user,
                        'identity.has_live_product_owner_permission(uuid, uuid, bigint, text)', 'EXECUTE'),
                    has_table_privilege(current_user, 'identity.product_owner_bindings', 'SELECT'),
                    has_table_privilege(current_user, 'identity.product_owner_bindings', 'UPDATE'),
                    has_table_privilege(current_user, 'identity.bootstrap_operations', 'SELECT'),
                    has_table_privilege(current_user, 'identity.bootstrap_operations', 'UPDATE'),
                    has_table_privilege(current_user, 'identity.bootstrap_challenges', 'SELECT'),
                    has_table_privilege(current_user, 'identity.bootstrap_challenges', 'UPDATE'),
                    has_schema_privilege('mdgsm_schema_owner', 'identity', 'USAGE'),
                    has_column_privilege('mdgsm_schema_owner', 'identity.accounts', 'updated_at_utc', 'UPDATE'),
                    has_column_privilege('mdgsm_schema_owner', 'identity.product_owner_bindings', 'bound_at_utc', 'UPDATE'),
                    has_column_privilege('mdgsm_schema_owner', 'identity.bootstrap_operations', 'completed_at_utc', 'UPDATE'),
                    has_column_privilege('mdgsm_schema_owner', 'identity.bootstrap_challenges', 'created_at_utc', 'UPDATE'),
                    has_column_privilege('mdgsm_schema_owner', 'identity.sessions', 'last_seen_at_utc', 'UPDATE'),
                    has_column_privilege('mdgsm_schema_owner', 'identity.permissions', 'display_name', 'UPDATE'),
                    has_column_privilege('mdgsm_schema_owner', 'identity.accounts', 'password_hash', 'UPDATE'),
                    has_column_privilege('mdgsm_schema_owner', 'identity.product_owner_bindings', 'account_id', 'UPDATE'),
                    has_column_privilege('mdgsm_schema_owner', 'identity.bootstrap_operations', 'payload_fingerprint', 'UPDATE'),
                    has_column_privilege('mdgsm_schema_owner', 'identity.bootstrap_challenges', 'verifier_digest', 'UPDATE'),
                    has_column_privilege('mdgsm_schema_owner', 'identity.sessions', 'revoked_at_utc', 'UPDATE'),
                    has_column_privilege('mdgsm_schema_owner', 'identity.permissions', 'is_active', 'UPDATE');
                """, connection))
            await using (var privilegeReader = await privileges.ExecuteReaderAsync())
            {
                Assert.True(await privilegeReader.ReadAsync());
                Assert.True(privilegeReader.GetBoolean(0), "Runtime must execute the scoped O-46 evidence function.");
                Assert.True(privilegeReader.GetBoolean(1), "Runtime must execute the scoped Owner-account reader.");
                Assert.True(privilegeReader.GetBoolean(2), "Runtime must execute the scoped live Owner-permission reader.");
                for (var index = 3; index < 9; index++)
                    Assert.False(privilegeReader.GetBoolean(index), "Runtime must not have direct access to O-46 evidence tables.");

                Assert.True(privilegeReader.GetBoolean(9), "The fixed function owner requires USAGE on IdentityAccess schema.");
                for (var index = 10; index < 16; index++)
                    Assert.True(privilegeReader.GetBoolean(index), "The fixed function owner requires one harmless column UPDATE privilege per row-locked relation.");
                for (var index = 16; index < 22; index++)
                    Assert.False(privilegeReader.GetBoolean(index), "The fixed function owner must not update credential, binding, claim, challenge verifier, session revocation or permission authority columns.");
            }

            // Exercise the actual production lookup and both persistence permission
            // paths under a connection whose startup role is mdgsm_runtime-equivalent.
            Assert.Equal(ProductOwnerBindingLookupStatus.BoundOwner,
                await runtimeOwnerLookup.GetStatusAsync(
                    MDGsm.IdentityAccess.Domain.AccountId.From(ownerAccountId), CancellationToken.None));
            Assert.Equal(ProductOwnerBindingLookupStatus.NotBound,
                await runtimeOwnerLookup.GetStatusAsync(
                    MDGsm.IdentityAccess.Domain.AccountId.From(Guid.CreateVersion7()), CancellationToken.None));

            await ExecuteAsync(connectionString,
                "UPDATE identity.accounts SET is_enabled = false WHERE account_id = @account_id;",
                ("account_id", ownerAccountId));
            // Owner identity must remain protected for reset/disable administration
            // even while its account is disabled, but operational permission must stop.
            Assert.Equal(ProductOwnerBindingLookupStatus.BoundOwner,
                await runtimeOwnerLookup.GetStatusAsync(
                    MDGsm.IdentityAccess.Domain.AccountId.From(ownerAccountId), CancellationToken.None));
            Assert.False(await runtimeAuthorizationStore.HasPermissionAsync(
                MDGsm.IdentityAccess.Domain.AccountId.From(ownerAccountId), "reports.read", CancellationToken.None));
            Assert.False(await runtimeAuthorizationStore.HasPermissionForLiveSessionAsync(
                MDGsm.IdentityAccess.Domain.AccountId.From(ownerAccountId), sessionId, 1, "reports.read", CancellationToken.None));

            await using (var disabledOwnerConnection = await runtimeDataSource.OpenConnectionAsync())
            await using (var disabledOwnerTransaction = await disabledOwnerConnection.BeginTransactionAsync())
            {
                var disabledOwnerAdapter = new IdentityAccessAuthorizationContractAdapter(
                    new FixedPrincipalAccessor(ownerAccountId, sessionId, 1),
                    new TestAuthorizationStore());
                var disabledOwnerPermission =
                    await disabledOwnerAdapter.EvaluateCurrentPermissionInTransactionAsync(
                        "reports.read",
                        disabledOwnerConnection,
                        disabledOwnerTransaction,
                        CancellationToken.None);
                Assert.Equal(PermissionDecisionStatus.Denied, disabledOwnerPermission.Status);
                Assert.Equal(
                    "immutable_owner_session_or_permission_not_active",
                    disabledOwnerPermission.ReasonCode);
                await disabledOwnerTransaction.CommitAsync();
            }

            await ExecuteAsync(connectionString,
                "UPDATE identity.accounts SET is_enabled = true WHERE account_id = @account_id;",
                ("account_id", ownerAccountId));
            Assert.Equal(ProductOwnerBindingLookupStatus.BoundOwner,
                await runtimeOwnerLookup.GetStatusAsync(
                    MDGsm.IdentityAccess.Domain.AccountId.From(ownerAccountId), CancellationToken.None));
            Assert.True(await runtimeAuthorizationStore.HasPermissionAsync(
                MDGsm.IdentityAccess.Domain.AccountId.From(ownerAccountId), "reports.read", CancellationToken.None));
            Assert.True(await runtimeAuthorizationStore.HasPermissionForLiveSessionAsync(
                MDGsm.IdentityAccess.Domain.AccountId.From(ownerAccountId), sessionId, 1, "reports.read", CancellationToken.None));

            // No direct SELECT or UPDATE is available to this Runtime role. Both the
            // pre-login evidence proof and normal-session Owner authorization must use
            // the bounded definer functions on this exact connection.
            await using var transaction = await connection.BeginTransactionAsync();

            await using (var ownerStatus = new NpgsqlCommand(
                "SELECT identity.is_product_owner_account(@account_id), identity.is_product_owner_account(@unknown_account_id);",
                connection, transaction))
            {
                ownerStatus.Parameters.AddWithValue("account_id", ownerAccountId);
                ownerStatus.Parameters.AddWithValue("unknown_account_id", Guid.CreateVersion7());
                await using var reader = await ownerStatus.ExecuteReaderAsync();
                Assert.True(await reader.ReadAsync());
                Assert.True(reader.GetBoolean(0), "The fixed reader must recognize the immutable enabled Owner.");
                Assert.False(reader.GetBoolean(1), "An unbound AccountId must not become Product Owner.");
            }

            var normalPermissionAdapter = new IdentityAccessAuthorizationContractAdapter(
                new FixedPrincipalAccessor(ownerAccountId, sessionId, 1),
                new TestAuthorizationStore());
            var ownerPermission = await normalPermissionAdapter.EvaluateCurrentPermissionInTransactionAsync(
                "reports.read", connection, transaction, CancellationToken.None);
            Assert.Equal(PermissionDecisionStatus.Allowed, ownerPermission.Status);
            Assert.Equal("immutable_installation_owner_binding", ownerPermission.ReasonCode);

            await using (var bootstrapPermission = new NpgsqlCommand(
                "SELECT identity.has_live_product_owner_permission(@account_id, @session_id, 1, @permission_key);",
                connection, transaction))
            {
                bootstrapPermission.Parameters.AddWithValue("account_id", ownerAccountId);
                bootstrapPermission.Parameters.AddWithValue("session_id", sessionId);
                bootstrapPermission.Parameters.AddWithValue("permission_key",
                    MDGsm.IdentityAccess.Domain.PermissionCatalog.BootstrapInitialOwnerResourceAssignments);
                Assert.False((bool)(await bootstrapPermission.ExecuteScalarAsync())!,
                    "The live Owner reader must never allow BOOTSTRAP_ONLY permissions.");
            }

            var valid = await adapter.ResolveInitialOwnerBindingInTransactionAsync(
                installationId, setupOperationId, connection, transaction, CancellationToken.None);

            Assert.Equal(BootstrapOwnerBindingStatus.BoundOwner, valid.Status);
            Assert.True(valid.IsBoundOwner);
            Assert.Equal(installationId, valid.InstallationId);
            Assert.Equal(setupOperationId, valid.SetupOperationId);
            Assert.Equal(ownerAccountId, valid.AccountId);
            Assert.Equal(BootstrapOwnerBindingContractVersion.Current, valid.BindingContractVersion);
            Assert.Equal(1, valid.ClaimPayloadFingerprintVersion);
            Assert.Equal(expectedClaimFingerprint, valid.ClaimPayloadFingerprint);
            Assert.NotNull(valid.ClaimCommittedAtUtc);
            Assert.Equal(TimeSpan.Zero, valid.ClaimCommittedAtUtc!.Value.Offset);
            Assert.Equal("durable_binding_and_claim_verified", valid.ReasonCode);

            var unknownInstallation = await adapter.ResolveInitialOwnerBindingInTransactionAsync(
                Guid.CreateVersion7(), Guid.CreateVersion7(), connection, transaction, CancellationToken.None);
            Assert.Equal(BootstrapOwnerBindingStatus.NotBound, unknownInstallation.Status);
            Assert.False(unknownInstallation.IsBoundOwner);

            var changedSetupOperation = await adapter.ResolveInitialOwnerBindingInTransactionAsync(
                installationId, Guid.CreateVersion7(), connection, transaction, CancellationToken.None);
            Assert.Equal(BootstrapOwnerBindingStatus.Denied, changedSetupOperation.Status);
            Assert.Equal("setup_operation_mismatch", changedSetupOperation.ReasonCode);
            Assert.False(changedSetupOperation.IsBoundOwner);

            var missingClaim = await adapter.ResolveInitialOwnerBindingInTransactionAsync(
                incompleteInstallationId, incompleteSetupOperationId, connection, transaction, CancellationToken.None);
            Assert.Equal(BootstrapOwnerBindingStatus.Unavailable, missingClaim.Status);
            Assert.Equal("matching_owner_claim_receipt_or_challenge_missing", missingClaim.ReasonCode);
            Assert.False(missingClaim.IsBoundOwner);

            // The binding, Account and both claim/challenge rows must remain protected
            // until the exact caller-owned transaction commits or rolls back.
            await AssertUpdateBlockedAsync(connectionString,
                "UPDATE identity.product_owner_bindings SET bound_at_utc = bound_at_utc WHERE installation_id = @id;",
                ("id", installationId));
            await AssertUpdateBlockedAsync(connectionString,
                "UPDATE identity.accounts SET is_enabled = is_enabled WHERE account_id = @id;",
                ("id", ownerAccountId));
            await AssertUpdateBlockedAsync(connectionString,
                "UPDATE identity.bootstrap_operations SET completed_at_utc = completed_at_utc WHERE setup_operation_id = @id;",
                ("id", setupOperationId));
            await AssertUpdateBlockedAsync(connectionString,
                "UPDATE identity.bootstrap_challenges SET operator_sid = operator_sid WHERE challenge_id = @id;",
                ("id", challengeId));
            await AssertUpdateBlockedAsync(connectionString,
                "UPDATE identity.sessions SET last_seen_at_utc = last_seen_at_utc WHERE session_id = @id;",
                ("id", sessionId));
            await AssertUpdateBlockedAsync(connectionString,
                "UPDATE identity.permissions SET is_active = is_active WHERE permission_id = @id;",
                ("id", permissionId));

            await transaction.CommitAsync();

            // Once the owner transaction ends, the same rows are no longer blocked by
            // this proof. The disposable fixture update is immediately rolled back.
            await AssertUpdateAvailableAsync(connectionString,
                "UPDATE identity.product_owner_bindings SET bound_at_utc = bound_at_utc WHERE installation_id = @id;",
                ("id", installationId));
            await AssertUpdateAvailableAsync(connectionString,
                "UPDATE identity.sessions SET last_seen_at_utc = last_seen_at_utc WHERE session_id = @id;",
                ("id", sessionId));
            await AssertUpdateAvailableAsync(connectionString,
                "UPDATE identity.permissions SET is_active = is_active WHERE permission_id = @id;",
                ("id", permissionId));

            // O-46 exact Claim replay locks the Challenge first, then performs
            // plain reads of the existing Claim receipt and immutable Owner binding.
            // The new verifier takes Binding + Account SHARE locks before it reaches
            // the Claim/Challenge SHARE locks. Prove this overlap does not deadlock:
            // Claim replay must complete its read-only checks and release Challenge,
            // after which the verifier must finish with BoundOwner.
            var proofApplicationName = "mdgsm-owner-proof-" + Guid.NewGuid().ToString("N");
            var proofConnectionBuilder = new NpgsqlConnectionStringBuilder(connectionString)
            {
                ApplicationName = proofApplicationName
            };

            await using var replayConnection = new NpgsqlConnection(connectionString);
            await replayConnection.OpenAsync();
            await using var replayTransaction = await replayConnection.BeginTransactionAsync();
            await using (var challengeLock = new NpgsqlCommand(
                "SELECT challenge_id FROM identity.bootstrap_challenges WHERE challenge_id = @id FOR UPDATE;",
                replayConnection, replayTransaction))
            {
                challengeLock.Parameters.AddWithValue("id", challengeId);
                Assert.Equal(challengeId, await challengeLock.ExecuteScalarAsync());
            }

            await using var proofConnection = new NpgsqlConnection(proofConnectionBuilder.ConnectionString);
            await proofConnection.OpenAsync();
            await using (var setProofRuntimeRole = new NpgsqlCommand(
                "SET ROLE " + QuoteIdentifier(runtimeRole) + ";", proofConnection))
                await setProofRuntimeRole.ExecuteNonQueryAsync();
            await using var proofTransaction = await proofConnection.BeginTransactionAsync();
            var replayRaceTask = adapter.ResolveInitialOwnerBindingInTransactionAsync(
                installationId, setupOperationId, proofConnection, proofTransaction, CancellationToken.None);

            await WaitForLockWaitAsync(connectionString, proofApplicationName, TimeSpan.FromSeconds(5));

            await using (var receiptRead = new NpgsqlCommand("""
                SELECT installation_id, account_id, challenge_id
                FROM identity.bootstrap_operations
                WHERE setup_operation_id = @operation;
                """, replayConnection, replayTransaction))
            {
                receiptRead.Parameters.AddWithValue("operation", setupOperationId);
                await using var reader = await receiptRead.ExecuteReaderAsync();
                Assert.True(await reader.ReadAsync());
                Assert.Equal(installationId, reader.GetGuid(0));
                Assert.Equal(ownerAccountId, reader.GetGuid(1));
                Assert.Equal(challengeId, reader.GetGuid(2));
            }

            await using (var bindingRead = new NpgsqlCommand("""
                SELECT account_id
                FROM identity.product_owner_bindings
                WHERE installation_id = @installation
                  AND setup_operation_id = @operation;
                """, replayConnection, replayTransaction))
            {
                bindingRead.Parameters.AddWithValue("installation", installationId);
                bindingRead.Parameters.AddWithValue("operation", setupOperationId);
                Assert.Equal(ownerAccountId, await bindingRead.ExecuteScalarAsync());
            }

            await replayTransaction.CommitAsync();
            var replayRaceDecision = await replayRaceTask.WaitAsync(TimeSpan.FromSeconds(5));
            Assert.Equal(BootstrapOwnerBindingStatus.BoundOwner, replayRaceDecision.Status);
            await proofTransaction.CommitAsync();
        }
        finally
        {
            await DropTestRelationsAndAccountsAsync(
                connectionString, ownerAccountId, incompleteAccountId, sessionId,
                permissionId, permissionCreated, functionOwnerRole, runtimeRole);
        }
    }

    private static async Task<string> OpenMarkedDisposableDatabaseAsync()
    {
        var connectionString = Environment.GetEnvironmentVariable("IdentityAccessBootstrapTestConnectionString");
        Assert.False(string.IsNullOrWhiteSpace(connectionString),
            "Bootstrap owner proof requires the dedicated disposable IdentityAccess PostgreSQL database.");

        var builder = new NpgsqlConnectionStringBuilder(connectionString);
        Assert.Contains(builder.Host, new[] { "127.0.0.1", "localhost", "::1" });
        Assert.Matches("^mdgsm_identityaccess_disposable_[0-9]+_[0-9]+$", builder.Database);

        await using var connection = new NpgsqlConnection(connectionString);
        await connection.OpenAsync();
        await using var marker = new NpgsqlCommand(
            "SELECT shobj_description(oid, 'pg_database') FROM pg_database WHERE datname=current_database();",
            connection);
        Assert.StartsWith("MDGSM_DISPOSABLE_TEST_DB;", (string?)await marker.ExecuteScalarAsync());
        return connectionString!;
    }

    private static async Task CreateTestRelationsAsync(
        string connectionString,
        string functionOwnerRole,
        string runtimeRole)
    {
        const string sql = """
            CREATE TABLE identity.product_owner_bindings
            (
                installation_id uuid PRIMARY KEY,
                account_id uuid NOT NULL UNIQUE REFERENCES identity.accounts(account_id) ON DELETE RESTRICT,
                setup_operation_id uuid NOT NULL UNIQUE,
                bound_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
                UNIQUE (installation_id, account_id)
            );

            CREATE TABLE identity.bootstrap_challenges
            (
                challenge_id uuid PRIMARY KEY,
                installation_id uuid NOT NULL,
                setup_operation_id uuid NOT NULL,
                challenge_request_id uuid NOT NULL,
                purpose text NOT NULL CHECK (purpose = 'OWNER_BOOTSTRAP'),
                operator_sid text NOT NULL,
                verifier_digest bytea NOT NULL CHECK (octet_length(verifier_digest) = 32),
                issue_request_fingerprint bytea NOT NULL CHECK (octet_length(issue_request_fingerprint) = 32),
                created_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
                expires_at_utc timestamptz NOT NULL,
                consumed_at_utc timestamptz NULL,
                revoked_at_utc timestamptz NULL,
                UNIQUE (installation_id, setup_operation_id, challenge_request_id),
                UNIQUE (verifier_digest),
                UNIQUE (challenge_id, installation_id, setup_operation_id),
                CHECK (expires_at_utc > created_at_utc),
                CHECK (expires_at_utc <= created_at_utc + interval '30 minutes'),
                CHECK (NOT (revoked_at_utc IS NOT NULL AND consumed_at_utc IS NOT NULL))
            );

            CREATE TABLE identity.bootstrap_operations
            (
                setup_operation_id uuid PRIMARY KEY,
                installation_id uuid NOT NULL,
                account_id uuid NOT NULL,
                challenge_id uuid NOT NULL UNIQUE,
                payload_fingerprint_version smallint NOT NULL CHECK (payload_fingerprint_version = 1),
                payload_fingerprint bytea NOT NULL CHECK (octet_length(payload_fingerprint) = 32),
                completed_at_utc timestamptz NOT NULL DEFAULT clock_timestamp(),
                FOREIGN KEY (installation_id, account_id)
                    REFERENCES identity.product_owner_bindings(installation_id, account_id) ON DELETE RESTRICT,
                FOREIGN KEY (challenge_id, installation_id, setup_operation_id)
                    REFERENCES identity.bootstrap_challenges(challenge_id, installation_id, setup_operation_id) ON DELETE RESTRICT
            );
            """;

        await using var connection = new NpgsqlConnection(connectionString);
        await connection.OpenAsync();
        await using (var command = new NpgsqlCommand(sql, connection))
            await command.ExecuteNonQueryAsync();

        var quotedOwner = QuoteIdentifier(functionOwnerRole);
        var quotedRuntime = QuoteIdentifier(runtimeRole);
        var roleSql = $"""
            DO $role$
            BEGIN
                IF NOT EXISTS (
                    SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'mdgsm_schema_owner'
                ) THEN
                    CREATE ROLE mdgsm_schema_owner
                        NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS NOINHERIT;
                END IF;
                IF NOT EXISTS (
                    SELECT 1
                    FROM pg_catalog.pg_roles
                    WHERE rolname = 'mdgsm_schema_owner'
                      AND NOT rolcanlogin AND NOT rolsuper AND NOT rolcreatedb
                      AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls
                      AND NOT rolinherit
                ) THEN
                    RAISE EXCEPTION 'The canonical migration schema-owner role has unexpected attributes.';
                END IF;
            END
            $role$;
            CREATE ROLE {quotedRuntime} NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT;
            GRANT USAGE, CREATE ON SCHEMA identity TO {quotedOwner};
            GRANT USAGE ON SCHEMA identity TO {quotedRuntime};
            GRANT SELECT ON
                identity.accounts,
                identity.sessions,
                identity.permissions,
                identity.roles,
                identity.account_roles,
                identity.role_permissions
                TO {quotedRuntime};
            GRANT SELECT ON
                identity.accounts,
                identity.product_owner_bindings,
                identity.bootstrap_operations,
                identity.bootstrap_challenges,
                identity.sessions,
                identity.permissions
                TO {quotedOwner};
            -- FOR SHARE needs UPDATE on at least one column per relation.
            -- Keep this limited to non-authority metadata and never give the
            -- NOLOGIN function owner broad UPDATE on these security tables.
            GRANT UPDATE (updated_at_utc) ON identity.accounts TO {quotedOwner};
            GRANT UPDATE (bound_at_utc) ON identity.product_owner_bindings TO {quotedOwner};
            GRANT UPDATE (completed_at_utc) ON identity.bootstrap_operations TO {quotedOwner};
            GRANT UPDATE (created_at_utc) ON identity.bootstrap_challenges TO {quotedOwner};
            GRANT UPDATE (last_seen_at_utc) ON identity.sessions TO {quotedOwner};
            GRANT UPDATE (display_name) ON identity.permissions TO {quotedOwner};
            SET ROLE {quotedOwner};
            """;
        await using (var createRoles = new NpgsqlCommand(roleSql, connection))
            await createRoles.ExecuteNonQueryAsync();

        var root = FindRepositoryRoot();
        var migrationPath = Path.Combine(root, "database", "migrations",
            "0031_identityaccess_owner_binding_evidence_reader.sql");
        var migrationSql = await File.ReadAllTextAsync(migrationPath);
        await using (var createFunction = new NpgsqlCommand(migrationSql, connection))
            await createFunction.ExecuteNonQueryAsync();

        var finishSql = $"""
            RESET ROLE;
            GRANT USAGE ON SCHEMA identity TO {quotedRuntime};
            GRANT EXECUTE ON FUNCTION identity.resolve_initial_owner_binding_evidence(uuid, uuid)
                TO {quotedRuntime};
            GRANT EXECUTE ON FUNCTION identity.is_product_owner_account(uuid)
                TO {quotedRuntime};
            GRANT EXECUTE ON FUNCTION identity.has_live_product_owner_permission(uuid, uuid, bigint, text)
                TO {quotedRuntime};
            """;
        await using var finish = new NpgsqlCommand(finishSql, connection);
        await finish.ExecuteNonQueryAsync();
    }

    private static string QuoteIdentifier(string value) =>
        "\"" + value.Replace("\"", "\"\"", StringComparison.Ordinal) + "\"";

    private static string FindRepositoryRoot()
    {
        var directory = new DirectoryInfo(AppContext.BaseDirectory);
        while (directory is not null && !File.Exists(Path.Combine(directory.FullName, "MDGsm.sln")))
            directory = directory.Parent;
        return directory?.FullName
            ?? throw new InvalidOperationException("MDGsm.sln was not found above the PostgreSQL proof output directory.");
    }

    private static async Task ExecuteAsync(
        string connectionString,
        string sql,
        params (string Name, object Value)[] parameters)
    {
        await using var connection = new NpgsqlConnection(connectionString);
        await connection.OpenAsync();
        await using var command = new NpgsqlCommand(sql, connection);
        foreach (var (name, value) in parameters)
            command.Parameters.AddWithValue(name, value);
        await command.ExecuteNonQueryAsync();
    }

    private static async Task InsertAccountAsync(string connectionString, Guid accountId, string loginName)
    {
        const string sql = """
            INSERT INTO identity.accounts
                (account_id, login_name, login_name_normalized, password_hash,
                 password_hash_version, is_enabled, is_bootstrap_account,
                 must_change_password, credential_version, failed_attempt_count,
                 email, created_at_utc, updated_at_utc)
            VALUES
                (@account, @login, @normalized, 'test-only-not-a-real-hash',
                 1, true, false, false, 1, 0,
                 @email, clock_timestamp(), clock_timestamp());
            """;
        await using var connection = new NpgsqlConnection(connectionString);
        await connection.OpenAsync();
        await using var command = new NpgsqlCommand(sql, connection);
        command.Parameters.AddWithValue("account", accountId);
        command.Parameters.AddWithValue("login", loginName);
        command.Parameters.AddWithValue("normalized", loginName.ToUpperInvariant());
        command.Parameters.AddWithValue("email", loginName + "@invalid.example");
        await command.ExecuteNonQueryAsync();
    }

    private static async Task InsertBindingAsync(
        string connectionString, Guid installationId, Guid accountId, Guid setupOperationId)
    {
        await using var connection = new NpgsqlConnection(connectionString);
        await connection.OpenAsync();
        await using var command = new NpgsqlCommand("""
            INSERT INTO identity.product_owner_bindings
                (installation_id, account_id, setup_operation_id, bound_at_utc)
            VALUES (@installation, @account, @operation, clock_timestamp());
            """, connection);
        command.Parameters.AddWithValue("installation", installationId);
        command.Parameters.AddWithValue("account", accountId);
        command.Parameters.AddWithValue("operation", setupOperationId);
        await command.ExecuteNonQueryAsync();
    }

    private static async Task<string> InsertConsumedChallengeAndClaimAsync(
        string connectionString,
        Guid installationId,
        Guid accountId,
        Guid setupOperationId,
        Guid challengeId)
    {
        var fingerprint = System.Security.Cryptography.SHA256.HashData(Guid.NewGuid().ToByteArray());
        var fingerprintHex = Convert.ToHexString(fingerprint).ToLowerInvariant();
        await using var connection = new NpgsqlConnection(connectionString);
        await connection.OpenAsync();
        await using var transaction = await connection.BeginTransactionAsync();

        await using (var challenge = new NpgsqlCommand("""
            INSERT INTO identity.bootstrap_challenges
                (challenge_id, installation_id, setup_operation_id, challenge_request_id, purpose, operator_sid,
             verifier_digest, issue_request_fingerprint, expires_at_utc, consumed_at_utc)
            VALUES (@challenge, @installation, @operation, @request, 'OWNER_BOOTSTRAP', 'S-1-5-21-TEST',
                    @verifier, @issue_fingerprint, clock_timestamp() + interval '10 minutes', clock_timestamp());
            """, connection, transaction))
        {
            challenge.Parameters.AddWithValue("challenge", challengeId);
            challenge.Parameters.AddWithValue("installation", installationId);
            challenge.Parameters.AddWithValue("operation", setupOperationId);
            challenge.Parameters.AddWithValue("request", Guid.CreateVersion7());
            challenge.Parameters.AddWithValue("verifier", System.Security.Cryptography.SHA256.HashData(Guid.NewGuid().ToByteArray()));
            challenge.Parameters.AddWithValue("issue_fingerprint", System.Security.Cryptography.SHA256.HashData(Guid.NewGuid().ToByteArray()));
            await challenge.ExecuteNonQueryAsync();
        }

        await using (var claim = new NpgsqlCommand("""
            INSERT INTO identity.bootstrap_operations
                (setup_operation_id, installation_id, account_id, challenge_id,
                 payload_fingerprint_version, payload_fingerprint, completed_at_utc)
            VALUES (@operation, @installation, @account, @challenge, 1, @fingerprint, clock_timestamp());
            """, connection, transaction))
        {
            claim.Parameters.AddWithValue("operation", setupOperationId);
            claim.Parameters.AddWithValue("installation", installationId);
            claim.Parameters.AddWithValue("account", accountId);
            claim.Parameters.AddWithValue("challenge", challengeId);
            claim.Parameters.AddWithValue("fingerprint", fingerprint);
            await claim.ExecuteNonQueryAsync();
        }

        await transaction.CommitAsync();
        return fingerprintHex;
    }

    private static async Task WaitForLockWaitAsync(
        string connectionString,
        string applicationName,
        TimeSpan timeout)
    {
        var deadline = DateTimeOffset.UtcNow + timeout;
        await using var connection = new NpgsqlConnection(connectionString);
        await connection.OpenAsync();

        while (DateTimeOffset.UtcNow < deadline)
        {
            await using var command = new NpgsqlCommand("""
                SELECT EXISTS
                (
                    SELECT 1
                    FROM pg_stat_activity
                    WHERE application_name = @application_name
                      AND wait_event_type = 'Lock'
                );
                """, connection);
            command.Parameters.AddWithValue("application_name", applicationName);
            if ((bool)(await command.ExecuteScalarAsync() ?? false))
                return;

            await Task.Delay(TimeSpan.FromMilliseconds(20));
        }

        throw new TimeoutException("The owner-binding verifier did not reach the expected Challenge row-lock wait.");
    }

    private static async Task AssertUpdateBlockedAsync(
        string connectionString,
        string sql,
        (string Name, object Value) parameter)
    {
        await using var connection = new NpgsqlConnection(connectionString);
        await connection.OpenAsync();
        await using var transaction = await connection.BeginTransactionAsync();
        await using (var timeout = new NpgsqlCommand("SET LOCAL lock_timeout = '250ms';", connection, transaction))
            await timeout.ExecuteNonQueryAsync();

        await using var update = new NpgsqlCommand(sql, connection, transaction);
        update.Parameters.AddWithValue(parameter.Name, parameter.Value);
        var exception = await Assert.ThrowsAsync<PostgresException>(() => update.ExecuteNonQueryAsync());
        Assert.Equal("55P03", exception.SqlState);
        await transaction.RollbackAsync();
    }

    private static async Task AssertUpdateAvailableAsync(
        string connectionString,
        string sql,
        (string Name, object Value) parameter)
    {
        await using var connection = new NpgsqlConnection(connectionString);
        await connection.OpenAsync();
        await using var transaction = await connection.BeginTransactionAsync();
        await using var update = new NpgsqlCommand(sql, connection, transaction);
        update.Parameters.AddWithValue(parameter.Name, parameter.Value);
        await update.ExecuteNonQueryAsync();
        await transaction.RollbackAsync();
    }

    private static async Task DropTestRelationsAndAccountsAsync(
        string connectionString,
        Guid ownerAccountId,
        Guid incompleteAccountId,
        Guid sessionId,
        Guid permissionId,
        bool permissionCreated,
        string functionOwnerRole,
        string runtimeRole)
    {
        await using var connection = new NpgsqlConnection(connectionString);
        await connection.OpenAsync();
        await using (var drop = new NpgsqlCommand("""
            DROP FUNCTION IF EXISTS identity.has_live_product_owner_permission(uuid, uuid, bigint, text);
            DROP FUNCTION IF EXISTS identity.is_product_owner_account(uuid);
            DROP FUNCTION IF EXISTS identity.resolve_initial_owner_binding_evidence(uuid, uuid);
            DROP TABLE IF EXISTS identity.bootstrap_operations;
            DROP TABLE IF EXISTS identity.bootstrap_challenges;
            DROP TABLE IF EXISTS identity.product_owner_bindings;
            """, connection))
            await drop.ExecuteNonQueryAsync();

        await using (var dropOwned = new NpgsqlCommand(
            "DROP OWNED BY " + QuoteIdentifier(runtimeRole) + ";",
            connection))
            await dropOwned.ExecuteNonQueryAsync();

        await using (var dropRoles = new NpgsqlCommand(
            "DROP ROLE " + QuoteIdentifier(runtimeRole) + ";",
            connection))
            await dropRoles.ExecuteNonQueryAsync();

        await using (var deleteSession = new NpgsqlCommand(
            "DELETE FROM identity.sessions WHERE session_id = @session_id;", connection))
        {
            deleteSession.Parameters.AddWithValue("session_id", sessionId);
            await deleteSession.ExecuteNonQueryAsync();
        }

        if (permissionCreated)
        {
            await using var deletePermission = new NpgsqlCommand(
                "DELETE FROM identity.permissions WHERE permission_id = @permission_id;", connection);
            deletePermission.Parameters.AddWithValue("permission_id", permissionId);
            await deletePermission.ExecuteNonQueryAsync();
        }

        await using var delete = new NpgsqlCommand(
            "DELETE FROM identity.accounts WHERE account_id = ANY(@accounts);", connection);
        delete.Parameters.AddWithValue("accounts", new[] { ownerAccountId, incompleteAccountId });
        await delete.ExecuteNonQueryAsync();
    }

    private sealed class TestPrincipalAccessor : IValidatedRequestPrincipalAccessor
    {
        public Guid AccountId => Guid.Empty;
        public Guid SessionId => Guid.Empty;
        public long CredentialVersion => 0;
        public DateTimeOffset AuthenticatedAtUtc => default;
    }

    private sealed class FixedPrincipalAccessor(
        Guid accountId,
        Guid sessionId,
        long credentialVersion) : IValidatedRequestPrincipalAccessor
    {
        public Guid AccountId => accountId;
        public Guid SessionId => sessionId;
        public long CredentialVersion => credentialVersion;
        public DateTimeOffset AuthenticatedAtUtc => DateTimeOffset.UtcNow;
    }

    private sealed class TestAuthorizationStore : IRequestAuthorizationStore
    {
        public Task<bool> HasPermissionForLiveSessionAsync(
            MDGsm.IdentityAccess.Domain.AccountId accountId,
            Guid sessionId,
            long credentialVersion,
            string permissionKey,
            CancellationToken cancellationToken) => Task.FromResult(false);
    }
}
