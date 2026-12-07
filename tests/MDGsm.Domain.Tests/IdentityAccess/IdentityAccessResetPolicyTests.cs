using System;
using System.Collections.Generic;
using System.Linq;
using MDGsm.IdentityAccess.Application;
using MDGsm.IdentityAccess.Domain;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

public sealed class IdentityAccessResetPolicyTests
{
    [Fact]
    public async Task Reset_rejects_global_administrator_target_and_records_reason()
    {
        var target = new Account(AccountId.New(), Username.Parse("globaladmin"), "old-hash", 1);
        var administrator = AccountId.New();
        var accounts = new Accounts(target);
        var roles = new Roles(true, true);
        var audit = new Audit();
        var sessions = new Sessions();
        var handler = CreateResetHandler(
            accounts, roles,
            new FixedOwnerBindingLookup(ProductOwnerBindingLookupStatus.NotBound,
                (administrator, ProductOwnerBindingLookupStatus.BoundOwner)),
            sessions, audit);

        var result = await handler.HandleAsync(administrator, target.Id, "temporary-value", "test", CancellationToken.None);

        Assert.False(result);
        Assert.Equal("identity.credentials.reset", roles.PermissionAsked);
        Assert.Equal(RoleCatalog.SuperAdmin, roles.RoleAsked);
        Assert.Contains(audit.Outcomes, x => x == "denied_super_admin_recovery_required");
        Assert.Equal(0, sessions.Revocations);
        Assert.Equal("old-hash", (await accounts.FindByIdAsync(target.Id, CancellationToken.None))!.PasswordHash);
    }

    [Fact]
    public async Task Reset_works_for_non_owner_account_only_when_actor_is_the_bound_owner()
    {
        var target = new Account(AccountId.New(), Username.Parse("ordinaryuser"), "old-hash", 1);
        var administrator = AccountId.New();
        var accounts = new Accounts(target);
        var roles = new Roles(true, false);
        var sessions = new Sessions();
        var handler = CreateResetHandler(
            accounts, roles,
            new FixedOwnerBindingLookup(ProductOwnerBindingLookupStatus.NotBound,
                (administrator, ProductOwnerBindingLookupStatus.BoundOwner)),
            sessions, new Audit());

        var result = await handler.HandleAsync(administrator, target.Id, "temporary-value", "test", CancellationToken.None);

        Assert.True(result);
        Assert.Equal(1, sessions.Revocations);
        var updated = await accounts.FindByIdAsync(target.Id, CancellationToken.None);
        Assert.True(updated!.MustChangePassword);
        Assert.Equal(2, updated.CredentialVersion);
    }

    [Fact]
    public async Task Reset_denies_unbound_actor_even_when_the_role_grants_owner_permission()
    {
        var target = new Account(AccountId.New(), Username.Parse("ordinaryuser"), "old-hash", 1);
        var administrator = AccountId.New();
        var accounts = new Accounts(target);
        var roles = new Roles(true, false);
        var audit = new Audit();
        var sessions = new Sessions();
        var handler = CreateResetHandler(
            accounts, roles,
            new FixedOwnerBindingLookup(ProductOwnerBindingLookupStatus.NotBound,
                (administrator, ProductOwnerBindingLookupStatus.NotBound)),
            sessions, audit);

        Assert.False(await handler.HandleAsync(administrator, target.Id, "temporary-value", "unbound-actor", CancellationToken.None));
        Assert.Null(roles.PermissionAsked);
        Assert.Null(roles.RoleAsked);
        Assert.Contains(audit.Outcomes, x => x == "denied_actor_not_product_owner");
        Assert.Equal(0, sessions.Revocations);
        Assert.Equal("old-hash", (await accounts.FindByIdAsync(target.Id, CancellationToken.None))!.PasswordHash);
    }

    [Fact]
    public async Task Reset_denies_when_actor_owner_binding_is_unavailable()
    {
        var target = new Account(AccountId.New(), Username.Parse("ordinaryuser"), "old-hash", 1);
        var administrator = AccountId.New();
        var accounts = new Accounts(target);
        var roles = new Roles(true, false);
        var audit = new Audit();
        var sessions = new Sessions();
        var handler = CreateResetHandler(
            accounts, roles,
            new FixedOwnerBindingLookup(ProductOwnerBindingLookupStatus.NotBound,
                (administrator, ProductOwnerBindingLookupStatus.Unavailable)),
            sessions, audit);

        Assert.False(await handler.HandleAsync(administrator, target.Id, "temporary-value", "unavailable-actor", CancellationToken.None));
        Assert.Null(roles.PermissionAsked);
        Assert.Contains(audit.Outcomes, x => x == "denied_actor_owner_binding_unavailable");
        Assert.Equal(0, sessions.Revocations);
    }

    [Fact]
    public async Task Reset_denies_immutable_product_owner_target_even_without_superadmin_role()
    {
        var target = new Account(AccountId.New(), Username.Parse("boundowner"), "old-hash", 1);
        var administrator = AccountId.New();
        var accounts = new Accounts(target);
        var roles = new Roles(true, false);
        var audit = new Audit();
        var sessions = new Sessions();
        var handler = CreateResetHandler(
            accounts, roles,
            new FixedOwnerBindingLookup(ProductOwnerBindingLookupStatus.NotBound,
                (administrator, ProductOwnerBindingLookupStatus.BoundOwner),
                (target.Id, ProductOwnerBindingLookupStatus.BoundOwner)),
            sessions, audit);

        var result = await handler.HandleAsync(administrator, target.Id, "temporary-value", "bound-owner-test", CancellationToken.None);

        Assert.False(result);
        Assert.Equal("identity.credentials.reset", roles.PermissionAsked);
        Assert.Null(roles.RoleAsked);
        Assert.Contains(audit.Outcomes, x => x == "denied_product_owner_binding");
        Assert.Equal(0, sessions.Revocations);
        var unchanged = await accounts.FindByIdAsync(target.Id, CancellationToken.None);
        Assert.Equal("old-hash", unchanged!.PasswordHash);
        Assert.False(unchanged.MustChangePassword);
    }

    [Fact]
    public async Task Reset_fails_closed_when_target_owner_binding_is_unavailable()
    {
        var target = new Account(AccountId.New(), Username.Parse("unknownbinding"), "old-hash", 1);
        var administrator = AccountId.New();
        var accounts = new Accounts(target);
        var roles = new Roles(true, false);
        var audit = new Audit();
        var sessions = new Sessions();
        var handler = CreateResetHandler(
            accounts, roles,
            new FixedOwnerBindingLookup(ProductOwnerBindingLookupStatus.Unavailable,
                (administrator, ProductOwnerBindingLookupStatus.BoundOwner),
                (target.Id, ProductOwnerBindingLookupStatus.Unavailable)),
            sessions, audit);

        var result = await handler.HandleAsync(administrator, target.Id, "temporary-value", "owner-lookup-unavailable-test", CancellationToken.None);

        Assert.False(result);
        Assert.Null(roles.RoleAsked);
        Assert.Contains(audit.Outcomes, x => x == "denied_owner_binding_unavailable");
        Assert.Equal(0, sessions.Revocations);
        var unchanged = await accounts.FindByIdAsync(target.Id, CancellationToken.None);
        Assert.Equal("old-hash", unchanged!.PasswordHash);
    }

    [Fact]
    public async Task Admin_account_disable_increments_credential_version_and_revokes_all_sessions()
    {
        var target = new Account(AccountId.New(), Username.Parse("manageduser"), "old-hash", 1);
        var administrator = AccountId.New();
        var accounts = new Accounts(target);
        var roles = new Roles(true, false);
        var sessions = new Sessions();
        var audit = new Audit();
        var handler = new AdminSetAccountEnabledHandler(
            new UnitOfWork(), accounts, roles,
            new FixedOwnerBindingLookup(ProductOwnerBindingLookupStatus.NotBound,
                (administrator, ProductOwnerBindingLookupStatus.BoundOwner)),
            sessions, audit, new FixedDatabaseClock(DateTimeOffset.UtcNow));

        var result = await handler.HandleAsync(administrator, target.Id, false, "disable-test", CancellationToken.None);

        Assert.True(result);
        var disabled = await accounts.FindByIdAsync(target.Id, CancellationToken.None);
        Assert.False(disabled!.IsEnabled);
        Assert.Equal(2, disabled.CredentialVersion);
        Assert.Equal(1, sessions.Revocations);
        Assert.Contains(audit.Outcomes, x => x == "disabled");

        var reenabled = await handler.HandleAsync(administrator, target.Id, true, "enable-test", CancellationToken.None);

        Assert.True(reenabled);
        var enabled = await accounts.FindByIdAsync(target.Id, CancellationToken.None);
        Assert.True(enabled!.IsEnabled);
        Assert.Equal(3, enabled.CredentialVersion);
        Assert.Equal(2, sessions.Revocations);
        Assert.Contains(audit.Outcomes, x => x == "enabled");
    }

    [Fact]
    public async Task Admin_account_state_change_is_denied_for_self_and_product_owner_target()
    {
        var target = new Account(AccountId.New(), Username.Parse("manageduser"), "old-hash", 1);
        var accounts = new Accounts(target);
        var roles = new Roles(true, false);
        var sessions = new Sessions();
        var audit = new Audit();

        var selfHandler = new AdminSetAccountEnabledHandler(
            new UnitOfWork(), accounts, roles,
            new FixedOwnerBindingLookup(ProductOwnerBindingLookupStatus.BoundOwner),
            sessions, audit, new FixedDatabaseClock(DateTimeOffset.UtcNow));

        Assert.False(await selfHandler.HandleAsync(
            target.Id, target.Id, false, "self-disable", CancellationToken.None));
        Assert.Contains(audit.Outcomes, x => x == "denied_self_account_state_change");
        Assert.True((await accounts.FindByIdAsync(target.Id, CancellationToken.None))!.IsEnabled);

        var ownerHandler = new AdminSetAccountEnabledHandler(
            new UnitOfWork(), accounts, roles,
            new FixedOwnerBindingLookup(ProductOwnerBindingLookupStatus.BoundOwner),
            sessions, audit, new FixedDatabaseClock(DateTimeOffset.UtcNow));

        Assert.False(await ownerHandler.HandleAsync(
            AccountId.New(), target.Id, false, "owner-disable", CancellationToken.None));
        Assert.Contains(audit.Outcomes, x => x == "denied_product_owner_binding");
        Assert.Equal(0, sessions.Revocations);
        Assert.True((await accounts.FindByIdAsync(target.Id, CancellationToken.None))!.IsEnabled);
    }

    [Fact]
    public async Task Admin_account_state_change_denies_an_unbound_actor_before_permission_evaluation()
    {
        var target = new Account(AccountId.New(), Username.Parse("manageduser"), "old-hash", 1);
        var administrator = AccountId.New();
        var accounts = new Accounts(target);
        var roles = new Roles(true, false);
        var sessions = new Sessions();
        var audit = new Audit();
        var handler = new AdminSetAccountEnabledHandler(
            new UnitOfWork(), accounts, roles,
            new FixedOwnerBindingLookup(ProductOwnerBindingLookupStatus.NotBound,
                (administrator, ProductOwnerBindingLookupStatus.NotBound)),
            sessions, audit, new FixedDatabaseClock(DateTimeOffset.UtcNow));

        Assert.False(await handler.HandleAsync(
            administrator, target.Id, false, "unbound-disable", CancellationToken.None));
        Assert.Null(roles.PermissionAsked);
        Assert.Contains(audit.Outcomes, x => x == "denied_actor_not_product_owner");
        Assert.True((await accounts.FindByIdAsync(target.Id, CancellationToken.None))!.IsEnabled);
        Assert.Equal(0, sessions.Revocations);
    }

    [Fact]
    public async Task Admin_account_state_change_fails_closed_when_actor_binding_is_unavailable()
    {
        var target = new Account(AccountId.New(), Username.Parse("unavailableactor"), "old-hash", 1);
        var administrator = AccountId.New();
        var accounts = new Accounts(target);
        var roles = new Roles(true, false);
        var audit = new Audit();
        var sessions = new Sessions();
        var handler = new AdminSetAccountEnabledHandler(
            new UnitOfWork(), accounts, roles,
            new FixedOwnerBindingLookup(ProductOwnerBindingLookupStatus.NotBound,
                (administrator, ProductOwnerBindingLookupStatus.Unavailable)),
            sessions, audit, new FixedDatabaseClock(DateTimeOffset.UtcNow));

        Assert.False(await handler.HandleAsync(
            administrator, target.Id, false, "unavailable-actor-state-change", CancellationToken.None));
        Assert.Null(roles.PermissionAsked);
        Assert.Contains(audit.Outcomes, x => x == "denied_actor_owner_binding_unavailable");
        Assert.True((await accounts.FindByIdAsync(target.Id, CancellationToken.None))!.IsEnabled);
        Assert.Equal(0, sessions.Revocations);
    }

    private static AdminResetPasswordHandler CreateResetHandler(
        Accounts accounts, Roles roles, IProductOwnerBindingLookup ownerBindings,
        Sessions sessions, Audit audit) =>
        new(new UnitOfWork(), accounts, new Hasher(), roles, ownerBindings,
            sessions, audit, new FixedDatabaseClock(DateTimeOffset.UtcNow));

    private sealed class FixedOwnerBindingLookup(
        ProductOwnerBindingLookupStatus defaultStatus,
        params (AccountId AccountId, ProductOwnerBindingLookupStatus Status)[] entries)
        : IProductOwnerBindingLookup
    {
        private readonly Dictionary<Guid, ProductOwnerBindingLookupStatus> _entries =
            entries.ToDictionary(entry => entry.AccountId.Value, entry => entry.Status);

        public Task<ProductOwnerBindingLookupStatus> GetStatusAsync(
            AccountId accountId, CancellationToken cancellationToken) =>
            Task.FromResult(_entries.TryGetValue(accountId.Value, out var status)
                ? status
                : defaultStatus);
    }

    private sealed class FixedDatabaseClock(DateTimeOffset now) : IDatabaseClock
    { public Task<DateTimeOffset> GetUtcNowAsync(CancellationToken ct) => Task.FromResult(now); }
    private sealed class UnitOfWork : IIdentityAccessUnitOfWork
    { public Task<T> ExecuteAsync<T>(Func<CancellationToken, Task<T>> operation, CancellationToken ct) => operation(ct); }
    private sealed class Accounts(Account account) : IAccountStore
    {
        private Account _account = account;
        public Task<Account?> FindByNormalizedUsernameAsync(string name, CancellationToken ct) => Task.FromResult<Account?>(null);
        public Task<Account?> FindByIdAsync(AccountId id, CancellationToken ct) => Task.FromResult<Account?>(_account.Id == id ? _account : null);
        public Task SaveAsync(Account value, CancellationToken ct) { _account = value; return Task.CompletedTask; }
    }
    private sealed class Hasher : IPasswordHasher
    {
        public short CurrentVersion => 1;
        public string DummyHash => "dummy";
        public string Hash(string password) => "hashed-new";
        public bool Verify(string hash, string password) => true;
    }
    private sealed class Roles(bool allowed, bool isGlobal) : IRolePermissionStore
    {
        public string? PermissionAsked { get; private set; }
        public string? RoleAsked { get; private set; }
        public Task<bool> HasPermissionAsync(AccountId id, string key, CancellationToken ct)
        { PermissionAsked = key; return Task.FromResult(allowed); }
        public Task<bool> HasRoleAsync(AccountId id, string key, CancellationToken ct)
        { RoleAsked = key; return Task.FromResult(isGlobal); }
    }
    private sealed class Sessions : ISessionStore
    {
        public int Revocations { get; private set; }
        public Task<bool> HasActiveSessionAsync(AccountId id, DateTimeOffset now, CancellationToken ct) => Task.FromResult(false);
        public Task<int> CountDistinctActiveAccountsAsync(DateTimeOffset now, CancellationToken ct) => Task.FromResult(0);
        public Task CreateAsync(AccountId id, byte[] digest, long version, Guid client, DateTimeOffset created, DateTimeOffset expiry, CancellationToken ct) => Task.CompletedTask;
        public Task RevokeAllForAccountAsync(AccountId id, DateTimeOffset now, string reason, CancellationToken ct) { Revocations++; return Task.CompletedTask; }
        public Task<bool> TryHeartbeatAsync(byte[] digest, long version, DateTimeOffset now, DateTimeOffset expiry, CancellationToken ct) => Task.FromResult(false);
        public Task<bool> TryRecordActivityAsync(byte[] digest, long version, DateTimeOffset now, DateTimeOffset expiry, CancellationToken ct) => Task.FromResult(false);
        public Task<bool> RevokeByDigestAsync(byte[] digest, DateTimeOffset now, string reason, CancellationToken ct) => Task.FromResult(false);
    }
    private sealed class Audit : IAuditWriter
    {
        public List<string> Outcomes { get; } = [];
        public Task AppendAsync(string type, AccountId? actor, AccountId? subject, string outcome, string correlation, CancellationToken ct)
        { Outcomes.Add(outcome); return Task.CompletedTask; }
    }
}
