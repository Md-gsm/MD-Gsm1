using System.Buffers.Binary;
using System.Security.Cryptography;
using System.Text;
using MDGsm.IdentityAccess.Application;
using MDGsm.IdentityAccess.Domain;
using MDGsm.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;
namespace MDGsm.Infrastructure.IdentityAccess;
public sealed class PostgresIdentityAccessStores(MdGsmDbContext db) :
 IAccountStore, ISessionStore, ILoginAttemptStore, IRolePermissionStore, IRequestAuthorizationStore, IAuditWriter, ISystemPolicyStore, IRecoveryStore, IRecoveryContactStore, IDatabaseClock
{
 public Task<DateTimeOffset> GetUtcNowAsync(CancellationToken ct) =>
  db.Database.SqlQuery<DateTimeOffset>($"SELECT clock_timestamp() AS \"Value\"").SingleAsync(ct);
 public async Task<Account?> FindByNormalizedUsernameAsync(string normalizedUsername,CancellationToken ct)
 {
  await db.Database.ExecuteSqlInterpolatedAsync($"SELECT account_id FROM identity.accounts WHERE login_name_normalized = {normalizedUsername} FOR UPDATE",ct);
  var row=await db.IdentityAccounts.SingleOrDefaultAsync(x=>x.LoginNameNormalized==normalizedUsername,ct);
  return row is null?null:Map(row);
 }
 public async Task<Account?> FindByIdAsync(AccountId id,CancellationToken ct)
 {
  await db.Database.ExecuteSqlInterpolatedAsync($"SELECT account_id FROM identity.accounts WHERE account_id = {id.Value} FOR UPDATE",ct);
  var row=await db.IdentityAccounts.SingleOrDefaultAsync(x=>x.AccountId==id.Value,ct);
  return row is null?null:Map(row);
 }
 public async Task SaveAsync(Account account,CancellationToken ct)
 {
  ArgumentNullException.ThrowIfNull(account);
  var row=await db.IdentityAccounts.SingleOrDefaultAsync(x=>x.AccountId==account.Id.Value,ct);
  if(row is null)
   throw new InvalidOperationException("IdentityAccess runtime cannot provision accounts; bootstrap and account creation require a separately authorized provisioning boundary.");
  row.LoginName=account.Username.DisplayValue;row.LoginNameNormalized=account.Username.NormalizedValue;
  row.PasswordHash=account.PasswordHash;row.PasswordHashVersion=account.PasswordHashVersion;
  row.MustChangePassword=account.MustChangePassword;row.IsEnabled=account.IsEnabled;row.CredentialVersion=account.CredentialVersion;
  row.FailedAttemptCount=account.FailedAttemptCount;row.FailureWindowStartedAt=account.FailureWindowStartedAt;row.LockedUntil=account.LockedUntil;
  row.UpdatedAtUtc=await GetUtcNowAsync(ct);await db.SaveChangesAsync(ct);
 }
 public Task<bool> HasActiveSessionAsync(AccountId id,DateTimeOffset now,CancellationToken ct)=>
  db.IdentitySessions.AnyAsync(x=>x.AccountId==id.Value&&x.RevokedAtUtc==null&&x.LeaseExpiresAtUtc>now
   &&x.LastSeenAtUtc>now-SessionPolicy.DefaultInactivityTimeout
   &&x.CreatedAtUtc>now-SessionPolicy.DefaultAbsoluteLifetime
   &&db.IdentityAccounts.Any(a=>a.AccountId==x.AccountId&&a.IsEnabled&&a.CredentialVersion==x.CredentialVersionAtIssue),ct);
 public Task<int> CountDistinctActiveAccountsAsync(DateTimeOffset now,CancellationToken ct)=>
  (from session in db.IdentitySessions
   join account in db.IdentityAccounts on session.AccountId equals account.AccountId
   where session.RevokedAtUtc==null&&session.LeaseExpiresAtUtc>now
    &&session.LastSeenAtUtc>now-SessionPolicy.DefaultInactivityTimeout
    &&session.CreatedAtUtc>now-SessionPolicy.DefaultAbsoluteLifetime
    &&!account.IsBootstrapAccount&&account.IsEnabled&&session.CredentialVersionAtIssue==account.CredentialVersion
   select session.AccountId).Distinct().CountAsync(ct);
 public async Task CreateAsync(AccountId id,byte[] tokenDigest,long credentialVersion,Guid clientInstanceId,DateTimeOffset createdAt,DateTimeOffset leaseExpiresAt,CancellationToken ct)
 {
  RequireDigest(tokenDigest,nameof(tokenDigest));
  db.IdentitySessions.Add(new(){SessionId=Guid.CreateVersion7(),AccountId=id.Value,TokenDigest=tokenDigest.ToArray(),CreatedAtUtc=createdAt,LastSeenAtUtc=createdAt,LeaseExpiresAtUtc=leaseExpiresAt,CredentialVersionAtIssue=credentialVersion,ClientInstanceId=clientInstanceId});
  await db.SaveChangesAsync(ct);
 }
 public async Task RevokeAllForAccountAsync(AccountId id,DateTimeOffset now,string reason,CancellationToken ct)
 { await db.IdentitySessions.Where(x=>x.AccountId==id.Value&&x.RevokedAtUtc==null).ExecuteUpdateAsync(s=>s.SetProperty(x=>x.RevokedAtUtc,now).SetProperty(x=>x.RevokeReason,reason),ct); }
 public async Task<bool> TryHeartbeatAsync(byte[] tokenDigest,long credentialVersion,DateTimeOffset now,DateTimeOffset newLeaseExpiry,CancellationToken ct)
 {
  if(tokenDigest is not {Length:32})return false;
  var count=await db.IdentitySessions.Where(x=>x.TokenDigest==tokenDigest&&x.RevokedAtUtc==null
    &&x.LeaseExpiresAtUtc>now
    &&x.LastSeenAtUtc>now-SessionPolicy.DefaultInactivityTimeout
    &&x.CreatedAtUtc>now-SessionPolicy.DefaultAbsoluteLifetime
    &&x.CredentialVersionAtIssue==credentialVersion
    &&db.IdentityAccounts.Any(a=>a.AccountId==x.AccountId&&a.IsEnabled&&a.CredentialVersion==credentialVersion))
   .ExecuteUpdateAsync(s=>s.SetProperty(x=>x.LeaseExpiresAtUtc,newLeaseExpiry),ct);
  return count==1;
 }
 public async Task<bool> TryRecordActivityAsync(byte[] tokenDigest,long credentialVersion,DateTimeOffset now,DateTimeOffset newLeaseExpiry,CancellationToken ct)
 {
  if(tokenDigest is not {Length:32})return false;
  var count=await db.IdentitySessions.Where(x=>x.TokenDigest==tokenDigest&&x.RevokedAtUtc==null
    &&x.LeaseExpiresAtUtc>now
    &&x.LastSeenAtUtc>now-SessionPolicy.DefaultInactivityTimeout
    &&x.CreatedAtUtc>now-SessionPolicy.DefaultAbsoluteLifetime
    &&x.CredentialVersionAtIssue==credentialVersion
    &&db.IdentityAccounts.Any(a=>a.AccountId==x.AccountId&&a.IsEnabled&&a.CredentialVersion==credentialVersion))
   .ExecuteUpdateAsync(s=>s.SetProperty(x=>x.LastSeenAtUtc,now).SetProperty(x=>x.LeaseExpiresAtUtc,newLeaseExpiry),ct);
  return count==1;
 }
 public async Task<bool> RevokeByDigestAsync(byte[] tokenDigest,DateTimeOffset now,string reason,CancellationToken ct)
 {
  if(tokenDigest is not {Length:32})return false;
  return await db.IdentitySessions.Where(x=>x.TokenDigest==tokenDigest&&x.RevokedAtUtc==null)
   .ExecuteUpdateAsync(s=>s.SetProperty(x=>x.RevokedAtUtc,now).SetProperty(x=>x.RevokeReason,reason),ct)==1;
 }
 public async Task RecordAsync(string loginDigest,string sourceDigest,string outcome,DateTimeOffset at,CancellationToken ct)
 {
  var login=Convert.FromHexString(loginDigest);var source=Convert.FromHexString(sourceDigest);RequireDigest(login,nameof(loginDigest));RequireDigest(source,nameof(sourceDigest));
  var persistedOutcome=outcome switch{"success"=>"success","capacity_rejected" or "source_rate_limited" or "throttled"=>"throttled","locked"=>"locked",_=>"failure"};
  db.IdentityLoginAttempts.Add(new(){AttemptId=Guid.CreateVersion7(),LoginNameDigest=login,SourceKeyDigest=source,Outcome=persistedOutcome,OccurredAtUtc=at});
  await db.SaveChangesAsync(ct);
 }
 public async Task<bool> IsSourceRateLimitedAsync(string sourceDigest,DateTimeOffset now,CancellationToken ct)
 {
  var digest=Convert.FromHexString(sourceDigest);RequireDigest(digest,nameof(sourceDigest));
  return await db.IdentityLoginAttempts.CountAsync(x=>x.SourceKeyDigest==digest&&x.Outcome!="success"&&x.OccurredAtUtc>now.AddMinutes(-5),ct)>=20;
 }
 public async Task<bool> HasPermissionAsync(AccountId id,string permissionKey,CancellationToken ct)
 {
  ct.ThrowIfCancellationRequested();
  if(PermissionCatalog.IsBootstrapOnly(permissionKey)) return false;
  if(!PermissionCatalog.IsKnown(permissionKey)) return false;

  if(await IsProductOwnerAccountReaderAvailableAsync(ct))
  {
   var ownerAllowed = await db.Database.SqlQuery<bool>($"""
    SELECT identity.is_product_owner_account({id.Value})
       AND EXISTS
       (
        SELECT 1
        FROM identity.accounts a
        WHERE a.account_id={id.Value}
          AND a.is_enabled
       )
       AND EXISTS
       (
        SELECT 1
        FROM identity.permissions p
        WHERE p.permission_key={permissionKey}
          AND p.is_active
       ) AS "Value"
    """).SingleAsync(ct);
   if(ownerAllowed) return true;
  }

  return await db.Database.SqlQuery<bool>($"""
   SELECT EXISTS
   (
     SELECT 1
     FROM identity.accounts a
     JOIN identity.account_roles ar ON ar.account_id=a.account_id
     JOIN identity.role_permissions rp ON rp.role_id=ar.role_id
     JOIN identity.permissions p ON p.permission_id=rp.permission_id
     WHERE a.account_id={id.Value}
       AND a.is_enabled
       AND p.permission_key={permissionKey}
       AND p.is_active
   ) AS "Value"
   """).SingleAsync(ct);
 }
 public async Task<bool> HasPermissionForLiveSessionAsync(
  AccountId accountId,Guid sessionId,long credentialVersion,string permissionKey,CancellationToken ct)
 {
  ct.ThrowIfCancellationRequested();
  if(PermissionCatalog.IsBootstrapOnly(permissionKey)) return false;
  if(!PermissionCatalog.IsKnown(permissionKey)) return false;

  if(await IsProductOwnerAccountReaderAvailableAsync(ct))
  {
   var isBoundOwner = await db.Database.SqlQuery<bool>($"""
    SELECT identity.is_product_owner_account({accountId.Value}) AS "Value"
    """).SingleAsync(ct);
   if(isBoundOwner)
   {
    // Owner identity is permanent, but operational permission is not. Once the
    // account is identified as the immutable Owner, a disabled account or invalid
    // session must be denied here; never fall back to ordinary role grants.
    if(!await IsLiveProductOwnerPermissionReaderAvailableAsync(ct))
     return false;

    return await db.Database.SqlQuery<bool>($"""
     SELECT identity.has_live_product_owner_permission(
      {accountId.Value}, {sessionId}, {credentialVersion}, {permissionKey}
     ) AS "Value"
     """).SingleAsync(ct);
   }
  }

  return await db.Database.SqlQuery<bool>($"""
   SELECT EXISTS
   (
     SELECT 1
     FROM identity.sessions s
     JOIN identity.accounts a ON a.account_id=s.account_id
     JOIN identity.account_roles ar ON ar.account_id=a.account_id
     JOIN identity.role_permissions rp ON rp.role_id=ar.role_id
     JOIN identity.permissions p ON p.permission_id=rp.permission_id
     WHERE s.session_id={sessionId}
       AND s.account_id={accountId.Value}
       AND s.revoked_at_utc IS NULL
       AND s.lease_expires_at_utc>clock_timestamp()
       AND s.last_seen_at_utc>clock_timestamp()-interval '15 minutes'
       AND s.created_at_utc>clock_timestamp()-interval '12 hours'
       AND s.credential_version_at_issue={credentialVersion}
       AND a.is_enabled
       AND a.credential_version={credentialVersion}
       AND p.permission_key={permissionKey}
       AND p.is_active
   ) AS "Value"
   """).SingleAsync(ct);
 }

 private async Task<bool> IsProductOwnerAccountReaderAvailableAsync(CancellationToken ct) =>
  await db.Database.SqlQuery<bool>(
   $"SELECT pg_catalog.to_regprocedure('identity.is_product_owner_account(uuid)') IS NOT NULL AS \"Value\"")
   .SingleAsync(ct);

 private async Task<bool> IsLiveProductOwnerPermissionReaderAvailableAsync(CancellationToken ct) =>
  await db.Database.SqlQuery<bool>(
   $"SELECT pg_catalog.to_regprocedure('identity.has_live_product_owner_permission(uuid,uuid,bigint,text)') IS NOT NULL AS \"Value\"")
   .SingleAsync(ct);
 public Task<bool> HasRoleAsync(AccountId id,string roleKey,CancellationToken ct)=>
  (from ar in db.IdentityAccountRoles join role in db.IdentityRoles on ar.RoleId equals role.RoleId where ar.AccountId==id.Value&&role.RoleKey==roleKey select role.RoleId).AnyAsync(ct);
 public async Task AppendAsync(string eventType,AccountId? actor,AccountId? subject,string outcome,string correlationId,CancellationToken ct)
 {
  db.IdentityAuditEvents.Add(new(){EventId=Guid.CreateVersion7(),OccurredAtUtc=await GetUtcNowAsync(ct),ActorAccountId=actor?.Value,SubjectAccountId=subject?.Value,EventType=eventType,Outcome=outcome,CorrelationId=correlationId});
  await db.SaveChangesAsync(ct);
 }
 public async Task<SessionPolicy> GetSessionPolicyAsync(CancellationToken ct)
 {
  var row=await db.IdentitySystemSettings.AsNoTracking().SingleAsync(x=>x.SettingsId==1,ct);
  return new SessionPolicy(row.MaxActiveUsers,TimeSpan.FromSeconds(row.HeartbeatIntervalSeconds),TimeSpan.FromSeconds(row.SessionLeaseSeconds)).Validate();
 }
 private static readonly byte[] RecoverySendAccountMarker = RecoveryMarker("send:account");
 private static readonly byte[] RecoverySendSourceMarker = RecoveryMarker("send:source");
 private static readonly byte[] RecoveryVerifyAccountMarker = RecoveryMarker("verify:account");
 private static readonly byte[] RecoveryVerifySourceMarker = RecoveryMarker("verify:source");

 public async Task<bool> TryCreateChallengeAsync(
  AccountId accountId,byte[] challengeDigest,byte[] sourceDigest,string channel,
  DateTimeOffset expiresAt,DateTimeOffset now,CancellationToken ct)
 {
  RequireDigest(challengeDigest,nameof(challengeDigest));
  RequireDigest(sourceDigest,nameof(sourceDigest));
  if(accountId.Value==Guid.Empty||channel!="email")return false;
  if(expiresAt<=now||expiresAt>now.AddMinutes(10))return false;

  await LockRecoveryAccountAndSourceAsync(accountId,sourceDigest,ct);
  if(!await db.IdentityAccounts.AnyAsync(x=>x.AccountId==accountId.Value&&x.IsEnabled,ct))return false;

  var accountSendLocked=await HasRecoveryAccountLockAsync(accountId,RecoverySendAccountMarker,now,ct);
  if(accountSendLocked)return false;
  var sourceSendLocked=await HasRecoverySourceLockAsync(RecoverySendSourceMarker,sourceDigest,now,ct);
  if(sourceSendLocked)return false;

  var accountHour=await CountRecoveryEventsAsync(accountId,RecoverySendAccountMarker,null,"success",now.AddHours(-1),ct);
  var accountDay=await CountRecoveryEventsAsync(accountId,RecoverySendAccountMarker,null,"success",now.AddHours(-24),ct);
  if(accountHour>=1||accountDay>=5)
  {
   AddRecoveryAttempt(accountId,RecoverySendAccountMarker,sourceDigest,"locked",now);
   await db.SaveChangesAsync(ct);
   return false;
  }

  var sourceHour=await CountRecoveryEventsAsync(null,RecoverySendSourceMarker,sourceDigest,"success",now.AddHours(-1),ct);
  var sourceDay=await CountRecoveryEventsAsync(null,RecoverySendSourceMarker,sourceDigest,"success",now.AddHours(-24),ct);
  if(sourceHour>=1||sourceDay>=5)
  {
   // A source-only lock cannot lock the target account and is scoped to the
   // HMACed source digest for 24 hours.
   AddRecoveryAttempt(null,RecoverySendSourceMarker,sourceDigest,"locked",now);
   await db.SaveChangesAsync(ct);
   return false;
  }

  await db.IdentityRecoveryChallenges
   .Where(x=>x.AccountId==accountId.Value&&x.Channel=="email"&&x.ConsumedAtUtc==null&&x.RevokedAtUtc==null)
   .ExecuteUpdateAsync(s=>s.SetProperty(x=>x.RevokedAtUtc,now),ct);
  db.IdentityRecoveryChallenges.Add(new()
  {
   ChallengeId=Guid.CreateVersion7(),AccountId=accountId.Value,
   ChallengeDigest=challengeDigest.ToArray(),Channel="email",
   CreatedAtUtc=now,ExpiresAtUtc=expiresAt
  });
  // Record issuance admission (not the delivery result) in the append-only
  // attempt ledger. The two markers support independent account/source budgets.
  AddRecoveryAttempt(accountId,RecoverySendAccountMarker,sourceDigest,"success",now);
  AddRecoveryAttempt(null,RecoverySendSourceMarker,sourceDigest,"success",now);
  await db.SaveChangesAsync(ct);
  return true;
 }

 public Task<string?> FindEmailAddressAsync(AccountId accountId,CancellationToken ct) =>
  db.IdentityAccounts.AsNoTracking().Where(x=>x.AccountId==accountId.Value)
   .Select(x=>x.Email).SingleOrDefaultAsync(ct);

 public async Task<bool> RevokeChallengeAsync(AccountId accountId,byte[] challengeDigest,string channel,DateTimeOffset now,CancellationToken ct)
 {
  if(challengeDigest is not {Length:32}||accountId.Value==Guid.Empty||channel != "email")return false;
  return await db.IdentityRecoveryChallenges
   .Where(x=>x.AccountId==accountId.Value&&x.ChallengeDigest==challengeDigest&&x.Channel==channel&&x.ConsumedAtUtc==null&&x.RevokedAtUtc==null)
   .ExecuteUpdateAsync(s=>s.SetProperty(x=>x.RevokedAtUtc,now),ct)==1;
 }

 public async Task<bool> TryConsumeChallengeAsync(
  AccountId accountId,byte[] challengeDigest,byte[] sourceDigest,string channel,
  DateTimeOffset now,CancellationToken ct)
 {
  if(challengeDigest is not {Length:32}||sourceDigest is not {Length:32}||
     accountId.Value==Guid.Empty||channel!="email")return false;

  await LockRecoveryAccountAndSourceAsync(accountId,sourceDigest,ct);
  if(!await db.IdentityAccounts.AnyAsync(x=>x.AccountId==accountId.Value&&x.IsEnabled,ct))return false;
  if(await HasRecoveryAccountLockAsync(accountId,RecoveryVerifyAccountMarker,now,ct)||
     await HasRecoverySourceLockAsync(RecoveryVerifySourceMarker,sourceDigest,now,ct))
   return false;

  var latest=await db.IdentityRecoveryChallenges
   .Where(x=>x.AccountId==accountId.Value&&x.Channel=="email")
   .OrderByDescending(x=>x.CreatedAtUtc)
   .ThenByDescending(x=>x.ChallengeId)
   .FirstOrDefaultAsync(ct);
  var challengeMarker=latest is null
   ? RecoveryMarker("verify:challenge:none")
   : RecoveryMarker("verify:challenge:"+latest.ChallengeId.ToString("N"));

  if(latest is not null&&await HasRecoveryAccountLockAsync(accountId,challengeMarker,now,ct))
   return false;

  var valid=latest is not null&&latest.ConsumedAtUtc is null&&latest.RevokedAtUtc is null&&
   latest.ExpiresAtUtc>now&&CryptographicOperations.FixedTimeEquals(latest.ChallengeDigest,challengeDigest);
  if(!valid)
  {
   await RecordFailedRecoveryProofAsync(accountId,challengeMarker,sourceDigest,now,ct);
   return false;
  }

  var consumed=await db.IdentityRecoveryChallenges
   .Where(x=>x.ChallengeId==latest!.ChallengeId&&x.AccountId==accountId.Value&&
    x.ChallengeDigest==challengeDigest&&x.Channel=="email"&&
    x.ConsumedAtUtc==null&&x.RevokedAtUtc==null&&x.ExpiresAtUtc>now)
   .ExecuteUpdateAsync(s=>s.SetProperty(x=>x.ConsumedAtUtc,now),ct);
  if(consumed!=1)
  {
   await RecordFailedRecoveryProofAsync(accountId,challengeMarker,sourceDigest,now,ct);
   return false;
  }

  AddRecoveryAttempt(accountId,RecoveryVerifyAccountMarker,sourceDigest,"success",now);
  AddRecoveryAttempt(accountId,challengeMarker,sourceDigest,"success",now);
  AddRecoveryAttempt(null,RecoveryVerifySourceMarker,sourceDigest,"success",now);
  await db.SaveChangesAsync(ct);
  return true;
 }

 private async Task RecordFailedRecoveryProofAsync(
  AccountId accountId,byte[] challengeMarker,byte[] sourceDigest,DateTimeOffset now,CancellationToken ct)
 {
  var accountFailures=await CountRecoveryEventsAsync(accountId,RecoveryVerifyAccountMarker,null,"failure",now.AddHours(-24),ct);
  var challengeFailures=await CountRecoveryEventsAsync(accountId,challengeMarker,null,"failure",now.AddHours(-24),ct);
  var sourceFailures=await CountRecoveryEventsAsync(null,RecoveryVerifySourceMarker,sourceDigest,"failure",now.AddHours(-24),ct);

  AddRecoveryAttempt(accountId,RecoveryVerifyAccountMarker,sourceDigest,"failure",now);
  AddRecoveryAttempt(accountId,challengeMarker,sourceDigest,"failure",now);
  AddRecoveryAttempt(null,RecoveryVerifySourceMarker,sourceDigest,"failure",now);

  if(accountFailures+1>=5)
   AddRecoveryAttempt(accountId,RecoveryVerifyAccountMarker,sourceDigest,"locked",now);
  if(challengeFailures+1>=5)
   AddRecoveryAttempt(accountId,challengeMarker,sourceDigest,"locked",now);
  if(sourceFailures+1>=5)
   AddRecoveryAttempt(null,RecoveryVerifySourceMarker,sourceDigest,"locked",now);

  await db.SaveChangesAsync(ct);
 }

 private Task<bool> HasRecoveryAccountLockAsync(
  AccountId accountId,byte[] marker,DateTimeOffset now,CancellationToken ct)=>
  db.IdentityLoginAttempts.AnyAsync(x=>x.AccountId==accountId.Value&&
   x.LoginNameDigest==marker&&x.Outcome=="locked"&&x.OccurredAtUtc>now.AddHours(-24),ct);

 private Task<bool> HasRecoverySourceLockAsync(
  byte[] marker,byte[] sourceDigest,DateTimeOffset now,CancellationToken ct)=>
  db.IdentityLoginAttempts.AnyAsync(x=>x.AccountId==null&&
   x.LoginNameDigest==marker&&x.SourceKeyDigest==sourceDigest&&
   x.Outcome=="locked"&&x.OccurredAtUtc>now.AddHours(-24),ct);

 private Task<int> CountRecoveryEventsAsync(
  AccountId? accountId,byte[] marker,byte[]? sourceDigest,string outcome,DateTimeOffset since,CancellationToken ct)
 {
  var query=db.IdentityLoginAttempts.Where(x=>
   x.LoginNameDigest==marker&&x.Outcome==outcome&&x.OccurredAtUtc>since);
  if(accountId is { } account)query=query.Where(x=>x.AccountId==account.Value);
  else query=query.Where(x=>x.AccountId==null);
  if(sourceDigest is not null)query=query.Where(x=>x.SourceKeyDigest==sourceDigest);
  return query.CountAsync(ct);
 }

 private void AddRecoveryAttempt(
  AccountId? accountId,byte[] marker,byte[] sourceDigest,string outcome,DateTimeOffset now)=>
  db.IdentityLoginAttempts.Add(new()
  {
   AttemptId=Guid.CreateVersion7(),AccountId=accountId?.Value,
   LoginNameDigest=marker.ToArray(),SourceKeyDigest=sourceDigest.ToArray(),
   Outcome=outcome,OccurredAtUtc=now
  });

 private async Task LockRecoveryAccountAndSourceAsync(
  AccountId accountId,byte[] sourceDigest,CancellationToken ct)
 {
  // Consistent lock order: account row first, then a transaction-scoped source lock.
  await db.Database.ExecuteSqlInterpolatedAsync(
   $"SELECT account_id FROM identity.accounts WHERE account_id = {accountId.Value} FOR UPDATE",ct);
  var sourceLock=BinaryPrimitives.ReadInt64BigEndian(sourceDigest.AsSpan(0,8))^unchecked((long)0x5245434F56455259);
  await db.Database.ExecuteSqlInterpolatedAsync(
   $"SELECT pg_advisory_xact_lock({sourceLock})",ct);
 }

 private static byte[] RecoveryMarker(string scope)=>
  SHA256.HashData(Encoding.UTF8.GetBytes("MDGsm.IdentityAccess.Recovery.v1:"+scope));
 private static Account Map(IdentityAccountRow row)=>Account.Rehydrate(AccountId.From(row.AccountId),Username.Parse(row.LoginName),row.PasswordHash,row.PasswordHashVersion,row.IsEnabled,row.MustChangePassword,row.CredentialVersion,row.FailedAttemptCount,row.FailureWindowStartedAt,row.LockedUntil,row.IsBootstrapAccount);
 private static void RequireDigest(byte[]? digest,string name){if(digest is not {Length:32})throw new ArgumentException("A 32-byte cryptographic digest is required.",name);}
}