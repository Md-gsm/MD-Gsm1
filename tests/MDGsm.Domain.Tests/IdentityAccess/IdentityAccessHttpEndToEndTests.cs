using MDGsm.IdentityAccess.Application;
using MDGsm.Client;
using System.Net;
using System.Text.Json;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using MDGsm.IdentityAccess.Contracts;
using MDGsm.Domain.Tests;
using MDGsm.Persons.Contracts;
using MDGsm.IdentityAccess.Domain;
using MDGsm.Host.Client;
using MDGsm.Infrastructure.IdentityAccess;
using MDGsm.Infrastructure.Persistence;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.TestHost;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.DependencyInjection.Extensions;
using Npgsql;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

[CollectionDefinition("IdentityAccessPostgres", DisableParallelization = true)]
public sealed class IdentityAccessPostgresCollection { }

/// <summary>
/// Exercises the real API host, HTTP login/token issuance, the session middleware,
/// mandatory password change, and a protected Persons request against disposable PostgreSQL.
/// </summary>
[Collection("IdentityAccessPostgres")]
public sealed class IdentityAccessHttpEndToEndTests
{
    [Fact]
    [Trait("Category", "Integration")]
    public async Task Http_login_issues_opaque_session_and_forced_password_change_unlocks_only_after_relogin()
    {
        var connectionString = Environment.GetEnvironmentVariable("IdentityAccessTestConnectionString");
        Assert.False(string.IsNullOrWhiteSpace(connectionString),
            "HTTP IdentityAccess test requires a dedicated disposable PostgreSQL database.");
        var parsed = new NpgsqlConnectionStringBuilder(connectionString);
        Assert.Contains(parsed.Host, new[] { "127.0.0.1", "localhost", "::1" });
        Assert.Matches("^mdgsm_identityaccess_disposable_[0-9]+_[0-9]+$", parsed.Database);

        await using (var guard = new NpgsqlConnection(connectionString))
        {
            await guard.OpenAsync();
            await using var marker = new NpgsqlCommand(
                "SELECT shobj_description(oid, 'pg_database') FROM pg_database WHERE datname = current_database();",
                guard);
            var comment = (string?)await marker.ExecuteScalarAsync();
            Assert.StartsWith("MDGSM_DISPOSABLE_TEST_DB; IdentityAccess integration test only", comment);
        }

        await using var disposableDatabase = await DisposableDatabase.CreateAsync(connectionString);
        connectionString = disposableDatabase.ConnectionString;

        var privacyKey = Convert.ToBase64String(Enumerable.Range(1, 32).Select(x => (byte)x).ToArray());
        var options = new DbContextOptionsBuilder<MdGsmDbContext>().UseNpgsql(connectionString).Options;
        var username = "httpflow" + Guid.NewGuid().ToString("N")[..12];
        const string initialPassword = "Initial-Password-2026!";
        const string changedPassword = "Changed-Password-2026!";
        var accountId = Guid.CreateVersion7();
        var protectedProductOwnerAccountId = Guid.CreateVersion7();
        var roleId = Guid.CreateVersion7();
        var managerAccountId = Guid.CreateVersion7();
        var managerRoleId = Guid.CreateVersion7();
        var managerUsername = "searchmgr" + Guid.NewGuid().ToString("N")[..12];
        const string managerPassword = "Search-Manager-Password-2026!";
        var ownerUsername = "storeowner" + Guid.NewGuid().ToString("N")[..12];
        const string ownerPassword = "Store-Owner-Password-2026!";
        var ownerRoleId = Guid.CreateVersion7();
        var searchPartyId = Guid.CreateVersion7();
        var now = DateTimeOffset.UtcNow;

        // Exercise the same ordered SQL migration path as staging before using EF.
        // EnsureCreated must not run here: it would pre-create IdentityAccess tables
        // and mask collisions or drift in migration 0003.
        await new DatabaseMigrationRunner().ApplyPendingAsync(
            connectionString, requireDisposableMarker: true);

        await using (var db = new MdGsmDbContext(options))
        {
            Assert.True(await db.IdentitySystemSettings.AnyAsync(x => x.SettingsId == 1),
                "Migration 0003 must seed the required singleton session-policy row.");

            var recoveryStore = new PostgresIdentityAccessStores(db);
            Assert.False(await recoveryStore.TryCreateChallengeAsync(
                AccountId.From(Guid.CreateVersion7()), new byte[32], new byte[32], "mobile",
                DateTimeOffset.UtcNow.AddMinutes(10), now, CancellationToken.None));

            var hasher = new PlatformPasswordHasher();
            var parsedUsername = Username.Parse(username);
            db.IdentityAccounts.Add(new IdentityAccountRow
            {
                AccountId = accountId,
                LoginName = parsedUsername.DisplayValue,
                LoginNameNormalized = parsedUsername.NormalizedValue,
                PasswordHash = hasher.Hash(initialPassword),
                PasswordHashVersion = hasher.CurrentVersion,
                MustChangePassword = true,
                IsEnabled = true,
                IsBootstrapAccount = false,
                CredentialVersion = 1,
                FailedAttemptCount = 0,
                CreatedAtUtc = now,
                UpdatedAtUtc = now
            });

            db.IdentityRoles.Add(new IdentityRoleRow
            {
                RoleId = roleId,
                RoleKey = RoleCatalog.Technician,
                DisplayName = "Technician",
                Description = "Disposable HTTP integration test Technician role",
                IsSystemRole = true,
                IsAssignable = false,
                CreatedAtUtc = now,
                UpdatedAtUtc = now
            });

            var readPermission = await db.IdentityPermissions
                .SingleOrDefaultAsync(x => x.PermissionKey == "persons.read");
            if (readPermission is null)
            {
                readPermission = new IdentityPermissionRow
                {
                    PermissionId = Guid.CreateVersion7(),
                    PermissionKey = "persons.read",
                    DisplayName = "Read Persons",
                    Description = "Read Persons records",
                    RiskLevel = "standard",
                    IsActive = true
                };
                db.IdentityPermissions.Add(readPermission);
            }
            else
            {
                readPermission.IsActive = true;
            }

            var resetPermission = await db.IdentityPermissions
                .SingleOrDefaultAsync(x => x.PermissionKey == "identity.credentials.reset");
            if (resetPermission is null)
            {
                resetPermission = new IdentityPermissionRow
                {
                    PermissionId = Guid.CreateVersion7(),
                    PermissionKey = "identity.credentials.reset",
                    DisplayName = "Reset employee credentials",
                    Description = "Disposable HTTP integration test credential-reset permission",
                    RiskLevel = "critical",
                    IsActive = true
                };
                db.IdentityPermissions.Add(resetPermission);
            }
            else
            {
                resetPermission.IsActive = true;
            }

            var updatePermission = await db.IdentityPermissions
                .SingleOrDefaultAsync(x => x.PermissionKey == "identity.accounts.update");
            if (updatePermission is null)
            {
                updatePermission = new IdentityPermissionRow
                {
                    PermissionId = Guid.CreateVersion7(),
                    PermissionKey = "identity.accounts.update",
                    DisplayName = "Update employee account state",
                    Description = "Disposable HTTP integration test account-state permission",
                    RiskLevel = "critical",
                    IsActive = true
                };
                db.IdentityPermissions.Add(updatePermission);
            }
            else
            {
                updatePermission.IsActive = true;
            }

            // The technician deliberately has the broad persons.read permission.
            // Search must still deny global access because row-level assignment scope is absent.
            db.IdentityAccountRoles.Add(new IdentityAccountRoleRow
            {
                AccountId = accountId,
                RoleId = roleId,
                AssignedAtUtc = now,
                AssignmentReason = "http-e2e-technician-search-security-test"
            });
            db.IdentityRolePermissions.Add(new IdentityRolePermissionRow
            {
                RoleId = roleId,
                PermissionId = readPermission.PermissionId
            });

            var ownerUsernameValue = Username.Parse(ownerUsername);
            db.IdentityAccounts.Add(new IdentityAccountRow
            {
                AccountId = protectedProductOwnerAccountId,
                LoginName = ownerUsernameValue.DisplayValue,
                LoginNameNormalized = ownerUsernameValue.NormalizedValue,
                DisplayName = "Product Owner",
                Email = "owner@mdgsm.invalid",
                PasswordHash = hasher.Hash(ownerPassword),
                PasswordHashVersion = hasher.CurrentVersion,
                MustChangePassword = false,
                IsEnabled = true,
                IsBootstrapAccount = true,
                CredentialVersion = 1,
                FailedAttemptCount = 0,
                CreatedAtUtc = now,
                UpdatedAtUtc = now
            });
            db.IdentityRoles.Add(new IdentityRoleRow
            {
                RoleId = ownerRoleId,
                RoleKey = RoleCatalog.SuperAdmin,
                DisplayName = "Product Owner",
                Description = "Disposable test-only immutable Product Owner account role",
                IsSystemRole = true,
                IsAssignable = false,
                CreatedAtUtc = now,
                UpdatedAtUtc = now
            });
            db.IdentityAccountRoles.Add(new IdentityAccountRoleRow
            {
                AccountId = protectedProductOwnerAccountId,
                RoleId = ownerRoleId,
                AssignedAtUtc = now,
                AssignmentReason = "http-e2e-bound-product-owner"
            });

            var managerUsernameValue = Username.Parse(managerUsername);
            db.IdentityAccounts.Add(new IdentityAccountRow
            {
                AccountId = managerAccountId,
                LoginName = managerUsernameValue.DisplayValue,
                LoginNameNormalized = managerUsernameValue.NormalizedValue,
                PasswordHash = hasher.Hash(managerPassword),
                PasswordHashVersion = hasher.CurrentVersion,
                MustChangePassword = false,
                IsEnabled = true,
                IsBootstrapAccount = false,
                CredentialVersion = 1,
                FailedAttemptCount = 0,
                CreatedAtUtc = now,
                UpdatedAtUtc = now
            });
            db.IdentityRoles.Add(new IdentityRoleRow
            {
                RoleId = managerRoleId,
                RoleKey = RoleCatalog.Manager,
                DisplayName = "Manager",
                Description = "Disposable HTTP integration test Manager role",
                IsSystemRole = true,
                IsAssignable = false,
                CreatedAtUtc = now,
                UpdatedAtUtc = now
            });
            db.IdentityAccountRoles.Add(new IdentityAccountRoleRow
            {
                AccountId = managerAccountId,
                RoleId = managerRoleId,
                AssignedAtUtc = now,
                AssignmentReason = "http-e2e-manager-search-positive-control"
            });
            db.IdentityRolePermissions.Add(new IdentityRolePermissionRow
            {
                RoleId = managerRoleId,
                PermissionId = readPermission.PermissionId
            });
            db.IdentityRolePermissions.Add(new IdentityRolePermissionRow
            {
                RoleId = ownerRoleId,
                PermissionId = resetPermission.PermissionId
            });
            db.IdentityRolePermissions.Add(new IdentityRolePermissionRow
            {
                RoleId = ownerRoleId,
                PermissionId = updatePermission.PermissionId
            });
            await db.SaveChangesAsync();
        }

        // Seed one synthetic Party that is discoverable only to a role authorized
        // for global Persons reads. The database is marked disposable and is dropped
        // at the end of this test.
        await using (var seedConnection = new NpgsqlConnection(connectionString))
        {
            await seedConnection.OpenAsync();
            await using var seedParty = new NpgsqlCommand("""
                INSERT INTO persons
                    (party_id, party_type, business_roles, given_name, family_name, created_by, updated_by)
                VALUES (@party, 1, 1, 'SearchGuard', 'CanaryParty', 'search-e2e', 'search-e2e');
                """, seedConnection);
            seedParty.Parameters.AddWithValue("party", searchPartyId);
            await seedParty.ExecuteNonQueryAsync();
        }

        // Provision the canonical N.6 runtime_app LOGIN only inside this marked,
        // disposable PostgreSQL instance. Authentication is local trust-only; no
        // reusable password or credential enters source control, CI variables or logs.
        var runtimeConnectionString = await PrepareRuntimePrincipalAsync(connectionString);
        await InstallRuntimeIdentityProbeAsync(connectionString);

        // The runtime principal may update an existing account, but it must never
        // create one. Bootstrap/account provisioning is a separate deployment boundary.
        var runtimeDbOptions = new DbContextOptionsBuilder<MdGsmDbContext>()
            .UseNpgsql(runtimeConnectionString).Options;
        await using (var runtimeDb = new MdGsmDbContext(runtimeDbOptions))
        {
            var runtimeStore = new PostgresIdentityAccessStores(runtimeDb);
            var unprovisioned = new Account(
                AccountId.New(),
                Username.Parse("unprovisioned" + Guid.NewGuid().ToString("N")[..8]),
                "test-only-hash",
                1);
            var exception = await Assert.ThrowsAsync<InvalidOperationException>(() =>
                runtimeStore.SaveAsync(unprovisioned, CancellationToken.None));
            Assert.Contains("cannot provision accounts", exception.Message, StringComparison.Ordinal);
        }

        using var factory = new WebApplicationFactory<global::Program>()
            .WithWebHostBuilder(web =>
            {
                web.ConfigureAppConfiguration((_, config) =>
                    config.AddInMemoryCollection(new Dictionary<string, string?>
                    {
                        ["ConnectionStrings:MDGsmDatabase"] = runtimeConnectionString,
                        ["IdentityAccess:PrivacyHmacKey"] = privacyKey,
                        ["IdentityAccess:HttpLoginEnabled"] = "true"
                    }));
                // Override both EF and the raw-Npgsql adapter data source so the real
                // host is guaranteed to use this test's newly-created isolated database.
                web.ConfigureTestServices(services =>
                {
                    services.RemoveAll<DbContextOptions<MdGsmDbContext>>();
                    services.RemoveAll<MdGsmDbContext>();
                    services.AddDbContext<MdGsmDbContext>(options => options.UseNpgsql(runtimeConnectionString));
                    services.RemoveAll<NpgsqlDataSource>();
                    services.AddSingleton(_ => NpgsqlDataSource.Create(runtimeConnectionString));
                    // Deliberately skew the host clock by two days. IdentityAccess
                    // login/session validation must still use PostgreSQL clock_timestamp().
                    services.RemoveAll<TimeProvider>();
                    services.AddSingleton<TimeProvider>(new FixedTimeProvider(DateTimeOffset.UtcNow.AddDays(-2)));
                });
            });
        using var client = factory.CreateClient();

        var partyUrl = "/api/v2/persons/" + Guid.CreateVersion7().ToString("D");
        var noToken = await client.GetAsync(partyUrl);
        Assert.Equal(HttpStatusCode.Unauthorized, noToken.StatusCode);
        var anonymousAccessContext = await client.GetAsync("/api/v1/identity/access-context");
        Assert.Equal(HttpStatusCode.Unauthorized, anonymousAccessContext.StatusCode);

        var anonymousNaturalParty = new CreateNaturalPartyRequest(
            "آزمایشی", "بدون نشست", ["Customer"], null, null, null, null, null, null,
            new PartyCommunicationPreferencesContract(true, true, false), "Unknown", null);
        using var anonymousWrite = new HttpRequestMessage(HttpMethod.Post, "/api/v2/persons")
        {
            Content = JsonContent.Create(new QuickRegisterNaturalPartyRequest(anonymousNaturalParty))
        };
        anonymousWrite.Headers.TryAddWithoutValidation("Idempotency-Key", Guid.CreateVersion7().ToString("D"));
        var anonymousWriteResult = await client.SendAsync(anonymousWrite);
        Assert.Equal(HttpStatusCode.Unauthorized, anonymousWriteResult.StatusCode);

        var heartbeatWithoutToken = await client.PostAsync("/api/v1/identity/heartbeat", content: null);
        Assert.Equal(HttpStatusCode.Unauthorized, heartbeatWithoutToken.StatusCode);

        var login = await client.PostAsJsonAsync("/api/v1/identity/login",
            new LoginRequest(username, initialPassword, Guid.CreateVersion7()));
        Assert.Equal(HttpStatusCode.OK, login.StatusCode);
        var runtimeIdentityProof = await VerifyRuntimeIdentityWasUsedByHttpApiAsync(connectionString);
        var evidencePath = Environment.GetEnvironmentVariable("MDGSM_RUNTIME_IDENTITY_EVIDENCE_PATH");
        if (!string.IsNullOrWhiteSpace(evidencePath))
        {
            var evidenceDirectory = Path.GetDirectoryName(evidencePath);
            if (!string.IsNullOrWhiteSpace(evidenceDirectory)) Directory.CreateDirectory(evidenceDirectory);
            var evidence = new
            {
                evidenceVersion = "1.0",
                evidenceId = "F03-RUNTIME-IDENTITY-HTTP-E2E",
                overallStatus = "PASS",
                repository = Environment.GetEnvironmentVariable("GITHUB_REPOSITORY"),
                workflowCommit = Environment.GetEnvironmentVariable("GITHUB_SHA"),
                workflowRunId = Environment.GetEnvironmentVariable("GITHUB_RUN_ID"),
                workflowRunAttempt = Environment.GetEnvironmentVariable("GITHUB_RUN_ATTEMPT"),
                database = new
                {
                    runtimeIdentityProof.DatabaseName,
                    runtimeIdentityProof.ServerVersion,
                    databaseMarker = "MDGSM_DISPOSABLE_TEST_DB; IdentityAccess HTTP end-to-end test"
                },
                api = new
                {
                    host = "WebApplicationFactory<Program> / ASP.NET Core TestServer",
                    method = "POST",
                    path = "/api/v1/identity/login",
                    httpStatus = (int)login.StatusCode,
                    applicationName = "MDGsm.Api.F03.HttpE2E",
                    sessionUser = "runtime_app",
                    currentUser = "runtime_app"
                },
                databaseWrites = new
                {
                    loginAttemptSuccessRows = runtimeIdentityProof.LoginAttemptWrites,
                    sessionInsertRows = runtimeIdentityProof.SessionWrites,
                    loginAuditRows = runtimeIdentityProof.AuditWrites,
                    rowsMatchingExpectedRuntimeIdentity = runtimeIdentityProof.MatchingIdentityWrites,
                    observedRows = runtimeIdentityProof.ObservedRows
                },
                allObservedWritesUsedRuntimeApp = runtimeIdentityProof.MatchingIdentityWrites == 3
            };
            await File.WriteAllTextAsync(evidencePath,
                JsonSerializer.Serialize(evidence, new JsonSerializerOptions { WriteIndented = true }));
        }
        Console.WriteLine("F03_RUNTIME_IDENTITY_HTTP_PASS: real API login wrote session, login-attempt and security-audit rows with session_user=current_user=runtime_app.");
        var issued = await login.Content.ReadFromJsonAsync<LoginResponse>();
        Assert.NotNull(issued);
        Assert.Matches("^[A-Za-z0-9_-]{43}$", issued!.AccessToken);
        Assert.True(issued.MustChangePassword);

        client.DefaultRequestHeaders.Authorization = new AuthenticationHeaderValue("Bearer", issued.AccessToken);
        var disabledAdminReset = await client.PostAsJsonAsync(
            "/api/v1/identity/accounts/password/reset",
            new AdminResetPasswordRequest(managerAccountId, "Temporary-Reset-Password-2026!"));
        Assert.Equal(HttpStatusCode.ServiceUnavailable, disabledAdminReset.StatusCode);

        var blockedUntilPasswordChange = await client.GetAsync(partyUrl);
        Assert.Equal(HttpStatusCode.Forbidden, blockedUntilPasswordChange.StatusCode);
        var accessContextDuringForcedPasswordChange = await client.GetAsync("/api/v1/identity/access-context");
        Assert.Equal(HttpStatusCode.Forbidden, accessContextDuringForcedPasswordChange.StatusCode);

        var changed = await client.PostAsJsonAsync("/api/v1/identity/password/change",
            new ChangePasswordRequest(initialPassword, changedPassword));
        Assert.Equal(HttpStatusCode.NoContent, changed.StatusCode);

        var revokedOldSession = await client.GetAsync(partyUrl);
        Assert.Equal(HttpStatusCode.Unauthorized, revokedOldSession.StatusCode);

        client.DefaultRequestHeaders.Authorization = null;
        var relogin = await client.PostAsJsonAsync("/api/v1/identity/login",
            new LoginRequest(username, changedPassword, Guid.CreateVersion7()));
        Assert.Equal(HttpStatusCode.OK, relogin.StatusCode);
        var active = await relogin.Content.ReadFromJsonAsync<LoginResponse>();
        Assert.NotNull(active);
        Assert.False(active!.MustChangePassword);

        client.DefaultRequestHeaders.Authorization = new AuthenticationHeaderValue("Bearer", active.AccessToken);
        var heartbeat = await client.PostAsync("/api/v1/identity/heartbeat", content: null);
        Assert.Equal(HttpStatusCode.NoContent, heartbeat.StatusCode);
        Assert.True(heartbeat.Headers.TryGetValues(
            IdentityAccessHttpHeaders.SessionLeaseExpiresAtUtc, out var leaseValues));
        Assert.True(DateTimeOffset.TryParse(
            leaseValues!.Single(),
            System.Globalization.CultureInfo.InvariantCulture,
            System.Globalization.DateTimeStyles.RoundtripKind,
            out var renewedLeaseExpiry));
        Assert.True(renewedLeaseExpiry > DateTimeOffset.UtcNow);

        // Exercise the real Search endpoint with its feature flag enabled. This second
        // host uses the marked disposable DB's test-admin connection so the Persons
        // search repository and control-plane tables are exercised end to end.
        using var searchFactory = new WebApplicationFactory<global::Program>()
            .WithWebHostBuilder(web =>
            {
                web.ConfigureAppConfiguration((_, config) =>
                    config.AddInMemoryCollection(new Dictionary<string, string?>
                    {
                        ["ConnectionStrings:MDGsmDatabase"] = connectionString,
                        ["IdentityAccess:PrivacyHmacKey"] = privacyKey,
                        ["IdentityAccess:HttpLoginEnabled"] = "true",
                        ["IdentityAccess:HttpAdminResetEnabled"] = "true",
                        ["IdentityAccess:HttpAccountManagementEnabled"] = "true",
                        ["Persons:SearchApiEnabled"] = "true"
                    }));
                // As in the primary host, bind both EF and raw Npgsql to this
                // marked disposable database; a config-only override can leave a
                // separately registered data source pointed at the default DB.
                web.ConfigureTestServices(services =>
                {
                    services.RemoveAll<DbContextOptions<MdGsmDbContext>>();
                    services.RemoveAll<MdGsmDbContext>();
                    services.AddDbContext<MdGsmDbContext>(options => options.UseNpgsql(connectionString));
                    services.RemoveAll<NpgsqlDataSource>();
                    services.AddSingleton(_ => NpgsqlDataSource.Create(connectionString));
                    // A test-only authoritative lookup. Production has no registered
                    // implementation until the immutable O-46 binding schema/resolver
                    // has been independently reviewed and reserved.
                    services.AddSingleton<IProductOwnerBindingLookup>(
                        new TestProductOwnerBindingLookup(protectedProductOwnerAccountId));
                });
            });
        using var searchClient = searchFactory.CreateClient();

        // Matrix v2.0 defaults each employee to one live session. A second host is
        // rejected until the original session is explicitly logged out.
        var blockedConcurrentLogin = await searchClient.PostAsJsonAsync("/api/v1/identity/login",
            new LoginRequest(username, changedPassword, Guid.CreateVersion7()));
        Assert.Equal(HttpStatusCode.Conflict, blockedConcurrentLogin.StatusCode);

        // Release the first host's session, then authenticate on the Search host itself.
        var releasedFirstSession = await client.PostAsync("/api/v1/identity/logout", content: null);
        Assert.Equal(HttpStatusCode.NoContent, releasedFirstSession.StatusCode);
        client.DefaultRequestHeaders.Authorization = null;

        var searchHostLogin = await searchClient.PostAsJsonAsync("/api/v1/identity/login",
            new LoginRequest(username, changedPassword, Guid.CreateVersion7()));
        Assert.Equal(HttpStatusCode.OK, searchHostLogin.StatusCode);
        var searchHostSession = await searchHostLogin.Content.ReadFromJsonAsync<LoginResponse>();
        Assert.NotNull(searchHostSession);
        Assert.False(searchHostSession!.MustChangePassword);
        searchClient.DefaultRequestHeaders.Authorization =
            new AuthenticationHeaderValue("Bearer", searchHostSession.AccessToken);
        var searchHostHeartbeat = await searchClient.PostAsync("/api/v1/identity/heartbeat", content: null);
        Assert.Equal(HttpStatusCode.NoContent, searchHostHeartbeat.StatusCode);
        var employeeAccessContext = await new IdentityAccessApiClient(searchClient)
            .GetCurrentProductOwnerAuthorityAsync(searchHostSession.AccessToken);
        Assert.Equal(ProductOwnerAuthorityStatus.NotOwner, employeeAccessContext.Status);
        Assert.Equal(accountId, employeeAccessContext.PrincipalAccountId);
        Assert.Matches("^[A-Za-z0-9_-]{43}$", searchHostSession.AccessToken);
        Assert.NotEqual(Guid.Empty, employeeAccessContext.PrincipalSessionId);
        Assert.Null(employeeAccessContext.BindingVersion);

        // A valid session is not sufficient: the current Technician has no
        // identity.credentials.reset grant and cannot reset the Manager account.
        var unauthorizedCredentialReset = await searchClient.PostAsJsonAsync(
            "/api/v1/identity/accounts/password/reset",
            new AdminResetPasswordRequest(managerAccountId, "Temporary-Reset-Password-2026!"));
        Assert.Equal(HttpStatusCode.Forbidden, unauthorizedCredentialReset.StatusCode);

        var unauthorizedAccountStateChange = await searchClient.PostAsJsonAsync(
            "/api/v1/identity/accounts/status",
            new SetAccountEnabledRequest(managerAccountId, false));
        Assert.Equal(HttpStatusCode.Forbidden, unauthorizedAccountStateChange.StatusCode);

        // A Manager who does have identity.credentials.reset still cannot reset
        // the immutable Product Owner binding, even though no SuperAdmin role is
        // implied by the O-46 initial Owner claim.
        var protectedOwnerReset = await searchClient.PostAsJsonAsync(
            "/api/v1/identity/accounts/password/reset",
            new AdminResetPasswordRequest(
                protectedProductOwnerAccountId,
                "Temporary-Reset-Password-2026!"));
        Assert.Equal(HttpStatusCode.Forbidden, protectedOwnerReset.StatusCode);

        var protectedOwnerStateChange = await searchClient.PostAsJsonAsync(
            "/api/v1/identity/accounts/status",
            new SetAccountEnabledRequest(protectedProductOwnerAccountId, false));
        Assert.Equal(HttpStatusCode.Forbidden, protectedOwnerStateChange.StatusCode);

        var technicianSearch = await searchClient.GetAsync("/api/v2/persons/search?term=SearchGuard");
        Assert.Equal(HttpStatusCode.Forbidden, technicianSearch.StatusCode);
        var technicianSearchBody = await technicianSearch.Content.ReadAsStringAsync();
        Assert.DoesNotContain(searchPartyId.ToString("D"), technicianSearchBody);
        Assert.DoesNotContain("CanaryParty", technicianSearchBody);

        // Party details and Search must share the same global-read policy.
        var technicianDetails = await searchClient.GetAsync($"/api/v2/persons/{searchPartyId:D}");
        Assert.Equal(HttpStatusCode.Forbidden, technicianDetails.StatusCode);

        await using (var verifyConnection = new NpgsqlConnection(connectionString))
        {
            await verifyConnection.OpenAsync();
            await using var verifyTechnician = new NpgsqlCommand("""
                SELECT
                    (SELECT count(*) FROM persons_search_security_violation_audit
                     WHERE actor_id = @actor AND violation_code = 'permission_denied'),
                    (SELECT count(*) FROM persons_search_actor_purpose_counters
                     WHERE actor_id = @actor AND purpose = 'persons.search'),
                    (SELECT count(*) FROM persons_access_audit
                     WHERE actor = @actor AND party_id = @party);
                """, verifyConnection);
            verifyTechnician.Parameters.AddWithValue("actor", accountId.ToString("D"));
            verifyTechnician.Parameters.AddWithValue("party", searchPartyId);
            await using var verifyReader = await verifyTechnician.ExecuteReaderAsync();
            Assert.True(await verifyReader.ReadAsync());
            Assert.Equal(1L, verifyReader.GetInt64(0)); // Denial is durably recorded.
            Assert.Equal(0L, verifyReader.GetInt64(1)); // Denied requests never consume Search quota.
            Assert.Equal(0L, verifyReader.GetInt64(2)); // Search/Details never read or audit a Party row.
        }

        // Release the technician account's Search-host session before switching to
        // the manager account. One live session per employee applies across hosts.
        var technicianSearchLogout = await searchClient.PostAsync("/api/v1/identity/logout", content: null);
        Assert.Equal(HttpStatusCode.NoContent, technicianSearchLogout.StatusCode);
        searchClient.DefaultRequestHeaders.Authorization = null;
        var managerLogin = await searchClient.PostAsJsonAsync("/api/v1/identity/login",
            new LoginRequest(managerUsername, managerPassword, Guid.CreateVersion7()));
        Assert.Equal(HttpStatusCode.OK, managerLogin.StatusCode);
        var managerSession = await managerLogin.Content.ReadFromJsonAsync<LoginResponse>();
        Assert.NotNull(managerSession);
        searchClient.DefaultRequestHeaders.Authorization =
            new AuthenticationHeaderValue("Bearer", managerSession!.AccessToken);

        // A separate employee client holds a live session while the bound Product
        // Owner uses the explicitly enabled administrative reset route.
        using var resetTargetClient = searchFactory.CreateClient();
        var resetTargetLogin = await resetTargetClient.PostAsJsonAsync("/api/v1/identity/login",
            new LoginRequest(username, changedPassword, Guid.CreateVersion7()));
        Assert.Equal(HttpStatusCode.OK, resetTargetLogin.StatusCode);
        var resetTargetSession = await resetTargetLogin.Content.ReadFromJsonAsync<LoginResponse>();
        Assert.NotNull(resetTargetSession);
        Assert.False(resetTargetSession!.MustChangePassword);
        resetTargetClient.DefaultRequestHeaders.Authorization =
            new AuthenticationHeaderValue("Bearer", resetTargetSession.AccessToken);
        Assert.Equal(HttpStatusCode.NoContent,
            (await resetTargetClient.PostAsync("/api/v1/identity/heartbeat", content: null)).StatusCode);

        // Manager must not be able to administer an employee account. The separate
        // immutable Product Owner account carries the approved owner-only permissions.
        var managerDisableAttempt = await searchClient.PostAsJsonAsync(
            "/api/v1/identity/accounts/status",
            new SetAccountEnabledRequest(accountId, false));
        Assert.Equal(HttpStatusCode.Forbidden, managerDisableAttempt.StatusCode);

        using var ownerClient = searchFactory.CreateClient();
        var ownerLogin = await ownerClient.PostAsJsonAsync("/api/v1/identity/login",
            new LoginRequest(ownerUsername, ownerPassword, Guid.CreateVersion7()));
        Assert.Equal(HttpStatusCode.OK, ownerLogin.StatusCode);
        var ownerSession = await ownerLogin.Content.ReadFromJsonAsync<LoginResponse>();
        Assert.NotNull(ownerSession);
        ownerClient.DefaultRequestHeaders.Authorization =
            new AuthenticationHeaderValue("Bearer", ownerSession!.AccessToken);
        var ownerAccessContext = await new IdentityAccessApiClient(ownerClient)
            .GetCurrentProductOwnerAuthorityAsync(ownerSession.AccessToken);
        Assert.Equal(ProductOwnerAuthorityStatus.BoundOwner, ownerAccessContext.Status);
        Assert.True(ownerAccessContext.IsBoundOwner);
        Assert.Equal(protectedProductOwnerAccountId, ownerAccessContext.PrincipalAccountId);
        Assert.Equal(1L, ownerAccessContext.BindingVersion);
        Assert.NotEqual(Guid.Empty, ownerAccessContext.PrincipalSessionId);

        // The API must turn an unavailable binding authority into HTTP 503 rather than
        // returning a non-owner decision or granting a default role-based fallback.
        using var unavailableFactory = new WebApplicationFactory<global::Program>()
            .WithWebHostBuilder(web =>
            {
                web.ConfigureAppConfiguration((_, config) =>
                    config.AddInMemoryCollection(new Dictionary<string, string?>
                    {
                        ["ConnectionStrings:MDGsmDatabase"] = connectionString,
                        ["IdentityAccess:PrivacyHmacKey"] = privacyKey,
                        ["IdentityAccess:HttpLoginEnabled"] = "true"
                    }));
                web.ConfigureTestServices(services =>
                {
                    services.RemoveAll<DbContextOptions<MdGsmDbContext>>();
                    services.RemoveAll<MdGsmDbContext>();
                    services.AddDbContext<MdGsmDbContext>(options => options.UseNpgsql(connectionString));
                    services.RemoveAll<NpgsqlDataSource>();
                    services.AddSingleton(_ => NpgsqlDataSource.Create(connectionString));
                    services.RemoveAll<IProductOwnerBindingLookup>();
                    services.AddSingleton<IProductOwnerBindingLookup>(new UnavailableProductOwnerBindingLookup());
                });
            });
        using var unavailableClient = unavailableFactory.CreateClient();
        var unavailableException = await Assert.ThrowsAsync<ApiClientException>(() =>
            new IdentityAccessApiClient(unavailableClient)
                .GetCurrentProductOwnerAuthorityAsync(ownerSession.AccessToken));
        Assert.Equal(HttpStatusCode.ServiceUnavailable, unavailableException.StatusCode);
        Assert.Equal("identity_owner_binding_unavailable", unavailableException.ErrorCode);

        var disabledAccount = await ownerClient.PostAsJsonAsync(
            "/api/v1/identity/accounts/status",
            new SetAccountEnabledRequest(accountId, false));
        Assert.Equal(HttpStatusCode.NoContent, disabledAccount.StatusCode);

        // Disabling an account immediately invalidates its active bearer session
        // and prevents a fresh login until an authorized re-enable occurs.
        Assert.Equal(HttpStatusCode.Unauthorized,
            (await resetTargetClient.PostAsync("/api/v1/identity/heartbeat", content: null)).StatusCode);
        resetTargetClient.DefaultRequestHeaders.Authorization = null;

        var disabledAccountLogin = await resetTargetClient.PostAsJsonAsync("/api/v1/identity/login",
            new LoginRequest(username, changedPassword, Guid.CreateVersion7()));
        Assert.Equal(HttpStatusCode.Unauthorized, disabledAccountLogin.StatusCode);

        var enabledAccount = await ownerClient.PostAsJsonAsync(
            "/api/v1/identity/accounts/status",
            new SetAccountEnabledRequest(accountId, true));
        Assert.Equal(HttpStatusCode.NoContent, enabledAccount.StatusCode);

        var reenabledAccountLogin = await resetTargetClient.PostAsJsonAsync("/api/v1/identity/login",
            new LoginRequest(username, changedPassword, Guid.CreateVersion7()));
        Assert.Equal(HttpStatusCode.OK, reenabledAccountLogin.StatusCode);
        var reenabledSession = await reenabledAccountLogin.Content.ReadFromJsonAsync<LoginResponse>();
        Assert.NotNull(reenabledSession);
        Assert.False(reenabledSession!.MustChangePassword);
        resetTargetClient.DefaultRequestHeaders.Authorization =
            new AuthenticationHeaderValue("Bearer", reenabledSession.AccessToken);
        Assert.Equal(HttpStatusCode.NoContent,
            (await resetTargetClient.PostAsync("/api/v1/identity/heartbeat", content: null)).StatusCode);

        const string temporaryPassword = "Owner-Temporary-Password-2026!";
        var managerResetAttempt = await searchClient.PostAsJsonAsync(
            "/api/v1/identity/accounts/password/reset",
            new AdminResetPasswordRequest(accountId, temporaryPassword));
        Assert.Equal(HttpStatusCode.Forbidden, managerResetAttempt.StatusCode);

        var administrativeReset = await ownerClient.PostAsJsonAsync(
            "/api/v1/identity/accounts/password/reset",
            new AdminResetPasswordRequest(accountId, temporaryPassword));
        Assert.Equal(HttpStatusCode.NoContent, administrativeReset.StatusCode);

        // Reset revokes every existing session before the temporary password can be
        // used. The next login is forced through the ordinary password-change flow.
        Assert.Equal(HttpStatusCode.Unauthorized,
            (await resetTargetClient.PostAsync("/api/v1/identity/heartbeat", content: null)).StatusCode);
        resetTargetClient.DefaultRequestHeaders.Authorization = null;

        var oldPasswordAfterReset = await resetTargetClient.PostAsJsonAsync("/api/v1/identity/login",
            new LoginRequest(username, changedPassword, Guid.CreateVersion7()));
        Assert.Equal(HttpStatusCode.Unauthorized, oldPasswordAfterReset.StatusCode);

        var temporaryLogin = await resetTargetClient.PostAsJsonAsync("/api/v1/identity/login",
            new LoginRequest(username, temporaryPassword, Guid.CreateVersion7()));
        Assert.Equal(HttpStatusCode.OK, temporaryLogin.StatusCode);
        var temporarySession = await temporaryLogin.Content.ReadFromJsonAsync<LoginResponse>();
        Assert.NotNull(temporarySession);
        Assert.True(temporarySession!.MustChangePassword);

        resetTargetClient.DefaultRequestHeaders.Authorization =
            new AuthenticationHeaderValue("Bearer", temporarySession.AccessToken);
        var forcedChange = await resetTargetClient.PostAsJsonAsync("/api/v1/identity/password/change",
            new ChangePasswordRequest(temporaryPassword, "Post-Reset-Password-2026!"));
        Assert.Equal(HttpStatusCode.NoContent, forcedChange.StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized,
            (await resetTargetClient.PostAsync("/api/v1/identity/heartbeat", content: null)).StatusCode);
        resetTargetClient.DefaultRequestHeaders.Authorization = null;

        var managerSearch = await searchClient.GetAsync("/api/v2/persons/search?term=SearchGuard");
        Assert.Equal(HttpStatusCode.OK, managerSearch.StatusCode);
        var managerSearchBody = await managerSearch.Content.ReadAsStringAsync();
        Assert.Contains(searchPartyId.ToString("D"), managerSearchBody);
        Assert.Contains("CanaryParty", managerSearchBody);

        await using (var verifyManagerConnection = new NpgsqlConnection(connectionString))
        {
            await verifyManagerConnection.OpenAsync();
            await using var verifyManager = new NpgsqlCommand("""
                SELECT count(*) FROM persons_access_audit
                WHERE actor = @actor AND party_id = @party;
                """, verifyManagerConnection);
            verifyManager.Parameters.AddWithValue("actor", managerAccountId.ToString("D"));
            verifyManager.Parameters.AddWithValue("party", searchPartyId);
            Assert.Equal(1L, (long)(await verifyManager.ExecuteScalarAsync())!);
        }

        // The natural/legal Persons write routes must be reachable through a live
        // IdentityAccess session but remain closed by default. Exercise them on the
        // Search host whose session is currently active; do not reuse a revoked token.
        var naturalParty = new CreateNaturalPartyRequest(
            "آزمایشی", "طبیعی", ["Customer"], null, null, null, null, null, null,
            new PartyCommunicationPreferencesContract(true, true, false), "Unknown", null);
        using var naturalWrite = new HttpRequestMessage(HttpMethod.Post, "/api/v2/persons")
        {
            Content = JsonContent.Create(new QuickRegisterNaturalPartyRequest(naturalParty))
        };
        naturalWrite.Headers.TryAddWithoutValidation("Idempotency-Key", Guid.CreateVersion7().ToString("D"));
        var naturalWriteDisabled = await searchClient.SendAsync(naturalWrite);
        Assert.Equal(HttpStatusCode.ServiceUnavailable, naturalWriteDisabled.StatusCode);
        var naturalWriteError = await naturalWriteDisabled.Content.ReadFromJsonAsync<Dictionary<string, string>>();
        Assert.Equal("persons_write_api_disabled", naturalWriteError!["error"]);

        var legalParty = new CreateLegalPartyRequest(
            "شرکت آزمایشی", null, null, null, ["Customer"], null, null, null, null, null,
            new PartyCommunicationPreferencesContract(true, true, false), "Unknown", null);
        using var legalWrite = new HttpRequestMessage(HttpMethod.Post, "/api/v2/persons/legal")
        {
            Content = JsonContent.Create(new QuickRegisterLegalPartyRequest(legalParty))
        };
        legalWrite.Headers.TryAddWithoutValidation("Idempotency-Key", Guid.CreateVersion7().ToString("D"));
        var legalWriteDisabled = await searchClient.SendAsync(legalWrite);
        Assert.Equal(HttpStatusCode.ServiceUnavailable, legalWriteDisabled.StatusCode);
        var legalWriteError = await legalWriteDisabled.Content.ReadFromJsonAsync<Dictionary<string, string>>();
        Assert.Equal("persons_write_api_disabled", legalWriteError!["error"]);

        // This proof is intentionally scoped to IdentityAccess. Persons/Finance grants
        // are not inferred from the current IdentityAccess-only runtime grant script.

        var ownerLogout = await ownerClient.PostAsync("/api/v1/identity/logout", content: null);
        Assert.Equal(HttpStatusCode.NoContent, ownerLogout.StatusCode);
        ownerClient.DefaultRequestHeaders.Authorization = null;

        // The Search client was switched to the manager token above. End each account's
        // session explicitly so the employee's one-session capacity is actually released.
        using (var managerLogoutRequest = new HttpRequestMessage(HttpMethod.Post, "/api/v1/identity/logout"))
        {
            managerLogoutRequest.Headers.Authorization =
                new AuthenticationHeaderValue("Bearer", managerSession!.AccessToken);
            var managerLogout = await searchClient.SendAsync(managerLogoutRequest);
            Assert.Equal(HttpStatusCode.NoContent, managerLogout.StatusCode);
        }

        using (var employeeLogoutRequest = new HttpRequestMessage(HttpMethod.Post, "/api/v1/identity/logout"))
        {
            employeeLogoutRequest.Headers.Authorization =
                new AuthenticationHeaderValue("Bearer", searchHostSession!.AccessToken);
            var employeeLogout = await searchClient.SendAsync(employeeLogoutRequest);
            Assert.Equal(HttpStatusCode.NoContent, employeeLogout.StatusCode);
        }

        searchClient.DefaultRequestHeaders.Authorization = null;
        client.DefaultRequestHeaders.Authorization = null;
        var wrongPassword = await client.PostAsJsonAsync("/api/v1/identity/login",
            new LoginRequest(username, "incorrect-password", Guid.CreateVersion7()));
        Assert.Equal(HttpStatusCode.Unauthorized, wrongPassword.StatusCode);

        // The later administrator reset replaced changedPassword and the forced
        // change above installed this final credential. A replay of the earlier
        // password must not be accepted after the reset transaction.
        var finalLogin = await client.PostAsJsonAsync("/api/v1/identity/login",
            new LoginRequest(username, "Post-Reset-Password-2026!", Guid.CreateVersion7()));
        Assert.Equal(HttpStatusCode.OK, finalLogin.StatusCode);
        var finalSession = await finalLogin.Content.ReadFromJsonAsync<LoginResponse>();
        Assert.NotNull(finalSession);
        Assert.False(finalSession!.MustChangePassword);

        client.DefaultRequestHeaders.Authorization =
            new AuthenticationHeaderValue("Bearer", finalSession.AccessToken);
        var finalHeartbeat = await client.PostAsync("/api/v1/identity/heartbeat", content: null);
        Assert.Equal(HttpStatusCode.NoContent, finalHeartbeat.StatusCode);

        var finalLogout = await client.PostAsync("/api/v1/identity/logout", content: null);
        Assert.Equal(HttpStatusCode.NoContent, finalLogout.StatusCode);
        var finalSessionRevoked = await client.PostAsync("/api/v1/identity/heartbeat", content: null);
        Assert.Equal(HttpStatusCode.Unauthorized, finalSessionRevoked.StatusCode);

        var repeatedLogout = await client.PostAsync("/api/v1/identity/logout", content: null);
        Assert.Equal(HttpStatusCode.NoContent, repeatedLogout.StatusCode);
    }
    private static async Task<string> PrepareRuntimePrincipalAsync(string adminConnectionString)
    {
        await using var admin = new NpgsqlConnection(adminConnectionString);
        await admin.OpenAsync();

        // Runtime and support roles are disposable test principals. In production,
        // LOGIN creation, secret delivery and membership remain DBA/deployment work.
        await using (var createRoles = new NpgsqlCommand("""
            DO $body$
            BEGIN
                IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'mdgsm_runtime') THEN
                    CREATE ROLE mdgsm_runtime NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT;
                END IF;
                IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'runtime_app') THEN
                    CREATE ROLE runtime_app LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE INHERIT;
                END IF;
                IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'runtime_privilege_probe_target') THEN
                    CREATE ROLE runtime_privilege_probe_target NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT;
                END IF;
                IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'migration_runner') THEN
                    CREATE ROLE migration_runner NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT;
                END IF;
                IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'backup_operator') THEN
                    CREATE ROLE backup_operator NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT;
                END IF;
                IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'reporting_ro') THEN
                    CREATE ROLE reporting_ro NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT;
                END IF;
                IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'emergency_operator') THEN
                    CREATE ROLE emergency_operator NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT;
                END IF;
                IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'runtime_test_schema_owner') THEN
                    CREATE ROLE runtime_test_schema_owner NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT;
                END IF;
            END
            $body$;
            GRANT mdgsm_runtime TO runtime_app;
            """, admin))
        {
            await createRoles.ExecuteNonQueryAsync();
        }

        var root = FindRepositoryRoot();
        var grantScript = await File.ReadAllTextAsync(Path.Combine(root,
            "database", "operations", "identityaccess-runtime-role-grants.sql"));
        await using (var applyGrants = new NpgsqlCommand(grantScript, admin))
        {
            await applyGrants.ExecuteNonQueryAsync();
        }

        // Windows PostgreSQL uses password authentication. The test-only LOGIN
        // receives a cryptographically random in-memory secret for this run only.
        var runtimePassword = DisposablePostgresLogin.CreatePassword();
        await DisposablePostgresLogin.SetPasswordAsync(adminConnectionString, "runtime_app", runtimePassword);
        var runtimeConnectionString = new NpgsqlConnectionStringBuilder(
            DisposablePostgresLogin.WithUser(adminConnectionString, "runtime_app", runtimePassword))
        {
            ApplicationName = "MDGsm.Api.F03.HttpE2E",
            IncludeErrorDetail = false
        }.ConnectionString;

        await using var runtime = new NpgsqlConnection(runtimeConnectionString);
        await runtime.OpenAsync();
        await using (var identity = new NpgsqlCommand("""
            SELECT current_user, r.rolcanlogin, r.rolsuper, r.rolcreatedb, r.rolcreaterole,
                   r.rolreplication, r.rolbypassrls, r.rolinherit,
                   pg_has_role(current_user, 'mdgsm_runtime', 'MEMBER'),
                   pg_has_role(current_user, 'migration_runner', 'MEMBER'),
                   pg_has_role(current_user, 'backup_operator', 'MEMBER'),
                   pg_has_role(current_user, 'reporting_ro', 'MEMBER'),
                   pg_has_role(current_user, 'emergency_operator', 'MEMBER'),
                   pg_has_role(current_user, 'runtime_test_schema_owner', 'MEMBER'),
                   (SELECT count(*) FROM pg_namespace n WHERE n.nspowner = r.oid),
                   (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                    WHERE c.relowner = r.oid AND n.nspname IN ('identity', 'public')),
                   (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                    WHERE p.proowner = r.oid AND n.nspname IN ('identity', 'public')),
                   has_schema_privilege(current_user, 'identity', 'CREATE'),
                   has_schema_privilege(current_user, 'public', 'CREATE')
            FROM pg_roles r WHERE r.rolname = current_user;
            """, runtime))
        await using (var reader = await identity.ExecuteReaderAsync())
        {
            Assert.True(await reader.ReadAsync());
            Assert.Equal("runtime_app", reader.GetString(0));
            Assert.True(reader.GetBoolean(1));
            Assert.False(reader.GetBoolean(2));
            Assert.False(reader.GetBoolean(3));
            Assert.False(reader.GetBoolean(4));
            Assert.False(reader.GetBoolean(5));
            Assert.False(reader.GetBoolean(6));
            Assert.True(reader.GetBoolean(7));
            Assert.True(reader.GetBoolean(8));  // the single approved runtime support group
            Assert.False(reader.GetBoolean(9)); // no migration credential inheritance
            Assert.False(reader.GetBoolean(10)); // no backup/restore identity inheritance
            Assert.False(reader.GetBoolean(11)); // no reporting identity inheritance
            Assert.False(reader.GetBoolean(12)); // no emergency identity inheritance
            Assert.False(reader.GetBoolean(13)); // no schema-owner membership
            Assert.Equal(0L, reader.GetInt64(14)); // no schema ownership
            Assert.Equal(0L, reader.GetInt64(15)); // no table/view/sequence ownership
            Assert.Equal(0L, reader.GetInt64(16)); // no function/procedure ownership
            Assert.False(reader.GetBoolean(17)); // no identity schema DDL
            Assert.False(reader.GetBoolean(18)); // no public schema DDL
        }

        // Verify effective object/column privileges, not merely grant-script text.
        await using (var matrix = new NpgsqlCommand("""
            SELECT
                has_table_privilege(current_user, 'identity.accounts', 'SELECT'),
                has_column_privilege(current_user, 'identity.accounts', 'password_hash', 'UPDATE'),
                NOT has_column_privilege(current_user, 'identity.accounts', 'email', 'UPDATE'),
                NOT has_table_privilege(current_user, 'identity.accounts', 'INSERT'),
                has_table_privilege(current_user, 'identity.sessions', 'INSERT'),
                has_column_privilege(current_user, 'identity.sessions', 'last_seen_at_utc', 'UPDATE'),
                NOT has_column_privilege(current_user, 'identity.sessions', 'created_at_utc', 'UPDATE'),
                has_table_privilege(current_user, 'identity.login_attempts', 'INSERT'),
                NOT has_table_privilege(current_user, 'identity.login_attempts', 'UPDATE'),
                has_column_privilege(current_user, 'identity.recovery_challenges', 'consumed_at_utc', 'UPDATE'),
                NOT has_table_privilege(current_user, 'identity.recovery_codes', 'SELECT'),
                NOT has_table_privilege(current_user, 'identity.recovery_codes', 'UPDATE'),
                has_table_privilege(current_user, 'identity.security_audit_events', 'INSERT'),
                NOT has_table_privilege(current_user, 'identity.security_audit_events', 'UPDATE'),
                has_column_privilege(current_user, 'identity.system_settings', 'updated_at_utc', 'UPDATE'),
                NOT has_column_privilege(current_user, 'identity.system_settings', 'max_active_users', 'UPDATE')
            """, runtime))
        await using (var matrixResult = await matrix.ExecuteReaderAsync())
        {
            Assert.True(await matrixResult.ReadAsync());
            for (var index = 0; index < 16; index++)
                Assert.True(matrixResult.GetBoolean(index), $"IdentityAccess privilege matrix assertion {index + 1} failed.");
        }

        // Positive SQL reads are executed using the same LOGIN configured into the API host.
        await using (var allowedRead = new NpgsqlCommand(
            "SELECT count(*) FROM identity.accounts; SELECT count(*) FROM identity.sessions;", runtime))
        {
            await allowedRead.ExecuteNonQueryAsync();
        }
        await AssertDeniedAsync(runtime, "CREATE TABLE identity.runtime_privilege_probe(id integer);");
        await AssertDeniedAsync(runtime, "CREATE TABLE public.runtime_privilege_probe(id integer);");
        await AssertDeniedAsync(runtime, "CREATE SEQUENCE public.runtime_privilege_probe_seq;");
        await AssertDeniedAsync(runtime, "ALTER TABLE identity.accounts ADD COLUMN runtime_probe text;");
        await AssertDeniedAsync(runtime, "DROP TABLE identity.accounts;");
        await AssertDeniedAsync(runtime, "TRUNCATE TABLE identity.sessions;");
        await AssertDeniedAsync(runtime, "INSERT INTO identity.accounts DEFAULT VALUES;");
        await AssertDeniedAsync(runtime, "DELETE FROM identity.sessions;");
        await AssertDeniedAsync(runtime, "UPDATE identity.accounts SET email = email;");
        await AssertDeniedAsync(runtime, "SELECT * FROM identity.recovery_codes LIMIT 0;");
        await AssertDeniedAsync(runtime, "UPDATE identity.recovery_codes SET used_at_utc = clock_timestamp() WHERE false;");
        await AssertDeniedAsync(runtime, "UPDATE identity.security_audit_events SET event_type = event_type;");
        await AssertDeniedAsync(runtime, "CREATE ROLE runtime_privilege_probe LOGIN;");
        await AssertDeniedAsync(runtime, "ALTER ROLE runtime_app SUPERUSER;");

        // PostgreSQL may report a GRANT without grantable privileges as a warning/no-op,
        // rather than throwing. Prove the target role's effective privilege remains absent.
        await using (var attemptedGrant = new NpgsqlCommand(
            "GRANT SELECT ON identity.accounts TO runtime_privilege_probe_target;", runtime))
        {
            await attemptedGrant.ExecuteNonQueryAsync();
        }
        await using (var grantResult = new NpgsqlCommand(
            "SELECT has_table_privilege('runtime_privilege_probe_target', 'identity.accounts', 'SELECT');",
            runtime))
        {
            Assert.False((bool)(await grantResult.ExecuteScalarAsync())!);
        }

        await AssertDeniedAsync(runtime, "SET ROLE postgres;");
        // All currently materialized Persons/Finance/temporary/merge objects are
        // outside IdentityAccess runtime ownership. The API runtime reaches them only
        // through an explicitly reviewed module command/function contract.
        await AssertDeniedAsync(runtime, "SELECT * FROM persons LIMIT 0;");
        await AssertDeniedAsync(runtime, "SELECT * FROM persons_contact_points LIMIT 0;");
        await AssertDeniedAsync(runtime, "SELECT * FROM persons_addresses LIMIT 0;");
        await AssertDeniedAsync(runtime, "SELECT * FROM persons_operations LIMIT 0;");
        await AssertDeniedAsync(runtime, "SELECT * FROM persons_access_audit LIMIT 0;");
        await AssertDeniedAsync(runtime, "SELECT * FROM persons_temporary_workflows LIMIT 0;");
        await AssertDeniedAsync(runtime, "SELECT * FROM persons_temporary_workflow_payloads LIMIT 0;");
        await AssertDeniedAsync(runtime, "SELECT * FROM persons_party_merge_records LIMIT 0;");
        await AssertDeniedAsync(runtime, "SELECT * FROM finance_party_accounts LIMIT 0;");
        await AssertDeniedAsync(runtime, "SELECT * FROM mdgsm_schema_version LIMIT 0;");
        await AssertDeniedAsync(runtime, "SELECT * FROM mdgsm_migration_history LIMIT 0;");
        await AssertDeniedAsync(runtime, "INSERT INTO persons DEFAULT VALUES;");
        await AssertDeniedAsync(runtime, "INSERT INTO finance_party_accounts DEFAULT VALUES;");

        return runtimeConnectionString;
    }

    private sealed record RuntimeHttpIdentityProbeEvidence(
        string DatabaseName,
        string ServerVersion,
        string DatabaseMarker,
        long LoginAttemptWrites,
        long SessionWrites,
        long AuditWrites,
        long MatchingIdentityWrites,
        string ObservedRows);

    private static async Task InstallRuntimeIdentityProbeAsync(string adminConnectionString)
    {
        await using var admin = new NpgsqlConnection(adminConnectionString);
        await admin.OpenAsync();
        await using var command = new NpgsqlCommand("""
            CREATE TABLE public.identity_runtime_http_probe
            (
                probe_id uuid PRIMARY KEY,
                observed_session_user text NOT NULL,
                observed_current_user text NOT NULL,
                application_name text NOT NULL,
                database_name text NOT NULL,
                relation_name text NOT NULL,
                recorded_value text NOT NULL,
                observed_at_utc timestamptz NOT NULL DEFAULT clock_timestamp()
            );

            GRANT USAGE ON SCHEMA public TO runtime_app;
            GRANT INSERT ON public.identity_runtime_http_probe TO runtime_app;

            CREATE OR REPLACE FUNCTION public.capture_identity_runtime_http_probe()
            RETURNS trigger
            LANGUAGE plpgsql
            SECURITY INVOKER
            SET search_path = pg_catalog, public
            AS $body$
            DECLARE
                inserted_row jsonb := to_jsonb(NEW);
            BEGIN
                INSERT INTO public.identity_runtime_http_probe
                    (probe_id, observed_session_user, observed_current_user, application_name,
                     database_name, relation_name, recorded_value)
                VALUES
                    (gen_random_uuid(), session_user::text, current_user::text,
                     current_setting('application_name'), current_database(),
                     TG_TABLE_SCHEMA || '.' || TG_TABLE_NAME,
                     CASE
                         WHEN TG_TABLE_NAME = 'login_attempts' THEN inserted_row ->> 'outcome'
                         WHEN TG_TABLE_NAME = 'security_audit_events' THEN inserted_row ->> 'event_type'
                         ELSE TG_OP
                     END);
                RETURN NEW;
            END
            $body$;

            CREATE TRIGGER trg_f03_runtime_identity_login_attempt
                AFTER INSERT ON identity.login_attempts
                FOR EACH ROW EXECUTE FUNCTION public.capture_identity_runtime_http_probe();
            CREATE TRIGGER trg_f03_runtime_identity_session
                AFTER INSERT ON identity.sessions
                FOR EACH ROW EXECUTE FUNCTION public.capture_identity_runtime_http_probe();
            CREATE TRIGGER trg_f03_runtime_identity_audit
                AFTER INSERT ON identity.security_audit_events
                FOR EACH ROW EXECUTE FUNCTION public.capture_identity_runtime_http_probe();
            """, admin);
        await command.ExecuteNonQueryAsync();
    }

    private static async Task<RuntimeHttpIdentityProbeEvidence> VerifyRuntimeIdentityWasUsedByHttpApiAsync(
        string adminConnectionString)
    {
        await using var admin = new NpgsqlConnection(adminConnectionString);
        await admin.OpenAsync();
        await using var command = new NpgsqlCommand("""
            SELECT
                current_database(),
                current_setting('server_version'),
                (SELECT shobj_description(oid, 'pg_database')
                   FROM pg_database WHERE datname = current_database()),
                (SELECT count(*) FROM public.identity_runtime_http_probe
                  WHERE relation_name = 'identity.login_attempts' AND recorded_value = 'success'),
                (SELECT count(*) FROM public.identity_runtime_http_probe
                  WHERE relation_name = 'identity.sessions' AND recorded_value = 'INSERT'),
                (SELECT count(*) FROM public.identity_runtime_http_probe
                  WHERE relation_name = 'identity.security_audit_events'
                    AND recorded_value = 'identity.login.succeeded'),
                (SELECT count(*) FROM public.identity_runtime_http_probe
                  WHERE observed_session_user = 'runtime_app'
                    AND observed_current_user = 'runtime_app'
                    AND application_name = 'MDGsm.Api.F03.HttpE2E'
                    AND database_name = current_database()),
                (SELECT COALESCE(string_agg(
                    relation_name || '=' || recorded_value ||
                    '[session_user=' || observed_session_user ||
                    ',current_user=' || observed_current_user ||
                    ',application_name=' || application_name ||
                    ',database_name=' || database_name || ']',
                    '; ' ORDER BY observed_at_utc), '')
                   FROM public.identity_runtime_http_probe);
            """, admin);
        await using var reader = await command.ExecuteReaderAsync();
        Assert.True(await reader.ReadAsync());
        var proof = new RuntimeHttpIdentityProbeEvidence(
            reader.GetString(0),
            reader.GetString(1),
            reader.IsDBNull(2) ? string.Empty : reader.GetString(2),
            reader.GetInt64(3),
            reader.GetInt64(4),
            reader.GetInt64(5),
            reader.GetInt64(6),
            reader.GetString(7));

        Assert.StartsWith(
            "MDGSM_DISPOSABLE_TEST_DB; IdentityAccess HTTP end-to-end test",
            proof.DatabaseMarker);
        Console.WriteLine(
            $"F03_RUNTIME_IDENTITY_OBSERVED: login_attempts={proof.LoginAttemptWrites}; sessions={proof.SessionWrites}; security_audit={proof.AuditWrites}; matching_identity={proof.MatchingIdentityWrites}; rows={proof.ObservedRows}");
        Assert.True(
            proof.LoginAttemptWrites == 1 && proof.SessionWrites == 1 && proof.AuditWrites == 1
                && proof.MatchingIdentityWrites == 3,
            $"F-03 HTTP identity proof expected exactly one login-attempt, one session and one login-audit insert, all with session_user=current_user=runtime_app. Counts: login_attempts={proof.LoginAttemptWrites}; sessions={proof.SessionWrites}; security_audit={proof.AuditWrites}; matching_identity={proof.MatchingIdentityWrites}. Rows: {proof.ObservedRows}");
        return proof;
    }

    private static async Task AssertDeniedAsync(NpgsqlConnection connection, string sql)
    {
        var exception = await Assert.ThrowsAsync<PostgresException>(async () =>
        {
            await using var command = new NpgsqlCommand(sql, connection);
            await command.ExecuteNonQueryAsync();
        });
        Assert.Equal("42501", exception.SqlState);
    }

    private static string FindRepositoryRoot()
    {
        for (var directory = new DirectoryInfo(AppContext.BaseDirectory);
             directory is not null;
             directory = directory.Parent)
        {
            if (File.Exists(Path.Combine(directory.FullName, "MDGsm.sln")))
                return directory.FullName;
        }

        throw new DirectoryNotFoundException(
            "Could not locate repository root from the IdentityAccess integration-test output directory.");
    }

    private sealed class TestProductOwnerBindingLookup(Guid boundOwnerAccountId)
        : IProductOwnerBindingLookup
    {
        public Task<ProductOwnerBindingLookupStatus> GetStatusAsync(
            AccountId accountId,
            CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            return Task.FromResult(accountId.Value == boundOwnerAccountId
                ? ProductOwnerBindingLookupStatus.BoundOwner
                : ProductOwnerBindingLookupStatus.NotBound);
        }
    }

    private sealed class UnavailableProductOwnerBindingLookup : IProductOwnerBindingLookup
    {
        public Task<ProductOwnerBindingLookupStatus> GetStatusAsync(
            AccountId accountId,
            CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            return Task.FromResult(ProductOwnerBindingLookupStatus.Unavailable);
        }
    }

    private sealed class FixedTimeProvider(DateTimeOffset utcNow) : TimeProvider
    {
        public override DateTimeOffset GetUtcNow() => utcNow;

        public override ITimer CreateTimer(TimerCallback callback, object? state,
            TimeSpan dueTime, TimeSpan period) =>
            TimeProvider.System.CreateTimer(callback, state, dueTime, period);
    }

    private sealed class DisposableDatabase(string adminConnectionString, string databaseName, string connectionString)
        : IAsyncDisposable
    {
        public string ConnectionString { get; } = connectionString;

        public static async Task<DisposableDatabase> CreateAsync(string sourceConnectionString)
        {
            var source = new NpgsqlConnectionStringBuilder(sourceConnectionString);
            var databaseName = $"mdgsm_identityaccess_disposable_{Environment.ProcessId}_{DateTime.UtcNow.Ticks}";
            var admin = new NpgsqlConnectionStringBuilder(sourceConnectionString) { Database = "postgres" };
            await using (var connection = new NpgsqlConnection(admin.ConnectionString))
            {
                await connection.OpenAsync();
                await using var create = new NpgsqlCommand($"CREATE DATABASE \"{databaseName}\"", connection);
                await create.ExecuteNonQueryAsync();
                await using var comment = new NpgsqlCommand(
                    $"COMMENT ON DATABASE \"{databaseName}\" IS 'MDGSM_DISPOSABLE_TEST_DB; IdentityAccess HTTP end-to-end test'",
                    connection);
                await comment.ExecuteNonQueryAsync();
            }

            source.Database = databaseName;
            return new DisposableDatabase(admin.ConnectionString, databaseName, source.ConnectionString);
        }

        public async ValueTask DisposeAsync()
        {
            await using var connection = new NpgsqlConnection(adminConnectionString);
            await connection.OpenAsync();
            await using var drop = new NpgsqlCommand($"DROP DATABASE IF EXISTS \"{databaseName}\" WITH (FORCE)", connection);
            await drop.ExecuteNonQueryAsync();
        }
    }

}
