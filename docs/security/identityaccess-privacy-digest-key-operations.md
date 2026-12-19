# IdentityAccess Privacy Digest Key Operations

The IdentityAccess privacy digest is HMAC-SHA256. It is deliberately separate from the opaque bearer-token digest: random 256-bit bearer tokens continue to use plain SHA-256, while login identifiers and source identifiers use a keyed HMAC.

## Required runtime secret

The service requires the configuration key `IdentityAccess:PrivacyHmacKey`. It is Base64 encoding of exactly 32 cryptographically random bytes. The key is independent from the PostgreSQL password, the API bearer-token digest, the Owner password and every other product secret.

### Central Windows installation

The central-server provisioner creates the key exactly once on a fresh PostgreSQL installation and writes it to:

`C:\ProgramData\MD-Gsm\Secrets\Api\identityaccess-privacy-hmac.dpapi`

The file is protected with Windows DPAPI `LocalMachine`. Its explicit DACL is restricted to the original provisioning administrator and SYSTEM with FullControl, plus the exact `NT SERVICE\MDGsmApi` service SID with Read only. The containing API Secrets directory uses the matching protected service-read boundary. The plaintext key is never written to appsettings, registry, installer state, logs, telemetry or support bundles.

Production appsettings contains only the protected file path and enables `IdentityAccess:HttpLoginEnabled`. Before the API reports database readiness, it must successfully load the protected key and construct the HMAC digest service. The Login endpoint remains fail-closed if any of the HTTP-login flag, PostgreSQL connection or HMAC key is unavailable.

Repair/resume validates DPAPI decryption, canonical Base64 encoding, exactly 256-bit key length, original file owner and the exact three-entry ACL. It never rotates, regenerates or overwrites an existing key. A missing or invalid key on an installation whose PostgreSQL state is already `ready` blocks Repair and API readiness; it does not silently create a new key and invalidate stored privacy digests. An interrupted first-install provisioning state may resume creation only under the original provisioning administrator identity.

### Other deployments

For non-installer deployments, provision the configuration key through the deployment secret store or the environment variable `IdentityAccess__PrivacyHmacKey`. The value must be Base64 encoding of exactly 32 cryptographically random bytes. The Windows central installer uses the DPAPI file provider instead; its protected provider is loaded after appsettings/environment configuration and is authoritative for the production process.

Generate a value for an independently managed deployment in PowerShell without writing it into the repository:

```powershell
$bytes = [Security.Cryptography.RandomNumberGenerator]::GetBytes(32)
[Convert]::ToBase64String($bytes)
```

Store the output in the host's protected secret store. Do not place it in appsettings files, source control, installer definitions, migration scripts, logs, telemetry, or support bundles. Do not reuse a password, token-signing key, database password, or another application's secret.

Startup fails closed if the key is missing, malformed, or not exactly 32 bytes. There is no development or production fallback. Automated integration tests inject test-only keys into in-memory configuration; those values are not deployable secrets.

## Rotation and data compatibility

HMAC output is deterministic only for the same input and key. Changing the key changes all privacy digests and therefore affects lookup, throttling, and correlation of previously stored digests. Do not rotate this key in place until a separately reviewed versioned dual-key/rehash migration is implemented and approved. The current implementation intentionally has no implicit key rotation or fallback behavior.

## Initial account bootstrap boundary

No fixed initial username/password pair is shipped. The central Windows installation enables the ordinary HTTPS Login endpoint only after the PostgreSQL runtime identity and machine-protected privacy HMAC key pass readiness checks. The first Owner is still created only by the one-time local O-46 ceremony; HTTP Login does not create, claim, reset or recover the Owner. The separate emergency recovery path for the global administrator remains distinct from ordinary administrator password reset.
