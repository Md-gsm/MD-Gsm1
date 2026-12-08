# IdentityAccess Recovery Code HMAC — Runtime Operations v0.1

**Status:** implementation contract for PR #147; deployment secret and runtime activation remain separately gated  
**Date:** 2026-12-07  
**Scope:** email-only Product Owner recovery; no SMS, offline recovery-code or schema change

## 1. Digest contract

A recovery code is generated from 32 bytes produced by the cryptographic random-number generator and is returned once as canonical Base64Url. PostgreSQL stores only:

`HMAC-SHA-256(K_recovery, raw_code)`

The recovery-code key is deliberately independent of the existing `IdentityAccess:PrivacyHmacKey`, which is used for login/source privacy digests. Recovery must not fall back to plain SHA-256, the privacy key, a hard-coded key, or any client-provided value.

## 2. Required secret

The dedicated configuration key is:

- Configuration path: `IdentityAccess:Recovery:CodeHmacKey`
- Environment variable: `IdentityAccess__Recovery__CodeHmacKey`
- Encoding: Base64
- Minimum key material: 32 cryptographically random bytes

Generate key material in a trusted deployment/security environment, not in the repository or build pipeline. Example PowerShell command:

```powershell
$bytes = [System.Security.Cryptography.RandomNumberGenerator]::GetBytes(32)
[Convert]::ToBase64String($bytes)
[System.Security.Cryptography.CryptographicOperations]::ZeroMemory($bytes)
```

Store the resulting value only in the deployment secret store or protected service environment. Never place the value in Git, appsettings checked into source, installer source, migration SQL, PostgreSQL, CI logs/artifacts, audit details, crash dumps or customer configuration.

The key is loaded lazily by the API service and its in-memory byte buffer is zeroed when the singleton is disposed. A missing, malformed or undersized key makes the Recovery digest provider unavailable. Both Recovery endpoints return `503 identity_recovery_unavailable`; they do not choose a weaker digest.

## 3. Approved quotas and atomic enforcement

All quota windows use the PostgreSQL UTC timestamp supplied by the IdentityAccess unit of work. Account and source counters are independent:

| Control | Limit | Result when exceeded |
|---|---:|---|
| Sends per account | 1 in rolling 1 hour | 24-hour account Recovery lock |
| Sends per account | 5 in rolling 24 hours | 24-hour account Recovery lock |
| Sends per source | 1 in rolling 1 hour | 24-hour source-only lock |
| Sends per source | 5 in rolling 24 hours | 24-hour source-only lock |
| Failed proofs per account | 5 in rolling 24 hours | 24-hour account Recovery lock |
| Failed proofs per challenge | 5 in rolling 24 hours | 24-hour challenge/account lock |
| Failed proofs per source | 5 in rolling 24 hours | 24-hour source-only lock |

A source-only lock blocks that source fingerprint and does not lock the target Product Owner account. Account-level counters aggregate across source addresses; changing IP/source cannot bypass an account quota or active account lock.

The persistence adapter serializes account operations by locking the account row and serializes source counters with a transaction-scoped PostgreSQL advisory lock. Counter/lock evidence is written to the existing `identity.login_attempts` ledger using domain-separated, non-reversible marker digests; source values are already HMACed with the separate privacy key. No email, raw source address, recovery code, code digest or HMAC key is written to that ledger.

## 4. Challenge and completion

- Email is the only supported channel.
- Challenge lifetime is exactly 600 seconds.
- Issuance revokes the previous unused challenge for the same account.
- The challenge is bound to the selected account and can be consumed once.
- Verification uses fixed-time digest comparison and conditional PostgreSQL consumption.
- Failed proof counters and the consume result are committed in the same IdentityAccess unit of work.
- Successful proof, password hash/version change, session revocation and audit append remain in one unit of work.
- Delivery failure revokes the unsent challenge; it is not counted as a user proof failure.
- Raw code and digest buffers are zeroed after use.

## 5. Activation boundary

These implementation changes do **not** activate Recovery in production. `IdentityAccess:EmailRecoveryEnabled` remains disabled by default. Activation still requires all existing independent gates: approved central Gmail OAuth secret provisioning, threat-model review of mailbox compromise/phishing, a valid dedicated Recovery HMAC key, an authoritative immutable Product Owner binding supplied by the separately gated Bootstrap/installer work, exact-head CI, and fresh independent review.

No Migration, table, column, DB grant, database principal, production owner-binding schema, or Runtime eligibility is added by this implementation slice. SMS and offline recovery codes remain disabled and are not fallback paths.
