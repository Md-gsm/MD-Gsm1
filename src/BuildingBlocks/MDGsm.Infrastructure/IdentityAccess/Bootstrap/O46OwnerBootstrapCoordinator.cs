using System.Runtime.Versioning;
using System.Security.Cryptography;
using MDGsm.IdentityAccess.Application;
using MDGsm.IdentityAccess.Domain;

namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;


/// <summary>
/// Protected local Journal port. Implementations must authenticate every
/// returned payload and preserve the exact PREPARED/TPM/COMMITTED protocol.
/// </summary>
public interface IO46OwnerBootstrapJournal
{
    Task<O46DecodedJournalRecord?> ReadLatestCommittedAsync(
        CancellationToken cancellationToken = default,
        WindowsLogonSessionBinding? authenticatedClientBinding = null,
        bool allowColdRecovery = false,
        bool readOnlyInspection = false);
    Task InitializeAsync(O46JournalPayload initialPayload, CancellationToken cancellationToken = default);
    Task AppendAsync(O46JournalPayload payload, CancellationToken cancellationToken = default);
}

/// <summary>
/// Adapter from the use-case Journal port to the authenticated durable NTFS/TPM
/// implementation. It permits only exact retries of the same pending payload.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class O46DurableOwnerBootstrapJournal(
    O46DurableJournalFileStore store,
    O46JournalRecordCodec codec,
    O46ServiceProcessIdentity serviceProcessIdentity,
    Guid installationId) : IO46OwnerBootstrapJournal
{
    private readonly O46DurableJournalFileStore _store =
        store ?? throw new ArgumentNullException(nameof(store));
    private readonly O46JournalRecordCodec _codec =
        codec ?? throw new ArgumentNullException(nameof(codec));
    private readonly O46ServiceProcessIdentity _serviceProcessIdentity =
        serviceProcessIdentity ?? throw new ArgumentNullException(nameof(serviceProcessIdentity));
    private readonly Guid _installationId = installationId != Guid.Empty
        ? installationId
        : throw new ArgumentException("The O-46 installation identifier is required.", nameof(installationId));

    public async Task<O46DecodedJournalRecord?> ReadLatestCommittedAsync(
        CancellationToken cancellationToken = default,
        WindowsLogonSessionBinding? authenticatedClientBinding = null,
        bool allowColdRecovery = false,
        bool readOnlyInspection = false)
    {
        var snapshot = await _store.ReadSnapshotAsync(cancellationToken);
        if (snapshot.Recovery.InstallationId != _installationId)
            throw new InvalidDataException("The O-46 Journal snapshot belongs to another installation.");

        if (snapshot.Recovery.CommittedRecords.Count == 0 &&
            snapshot.Recovery.PreparedRecords.Count == 0)
        {
            if (snapshot.Recovery.AuthoritativeTpmCounter != 0)
                throw new InvalidDataException("An empty O-46 Journal cannot be paired with a non-zero TPM counter.");
            return null;
        }

        if (snapshot.PreparedRecord is not null)
        {
            var pendingDecision = O46JournalRecoveryClassifier.Classify(snapshot.Recovery);
            if (pendingDecision.Disposition is not (
                O46JournalRecoveryDisposition.RetryExactPendingTransition or
                O46JournalRecoveryDisposition.FinalizeExactPreparedRecord))
            {
                throw new InvalidDataException(
                    $"The O-46 pending Journal transition cannot be reconciled safely: {pendingDecision.Reason}");
            }

            // Host startup may inspect a valid PREPARED record to decide whether
            // the one-time endpoint is terminal, but it must not advance/finalize
            // that record before a fresh Pipe token proves the original logon
            // session. The service process ID is provenance, not user identity.
            if (authenticatedClientBinding is null)
            {
                return snapshot.LatestCommittedRecord
                    ?? throw new InvalidDataException(
                        "The O-46 Journal has a PREPARED transition without a committed anchor.");
            }

            var currentBinding = authenticatedClientBinding.Value.Validate();
            if (currentBinding.ServiceInstanceId != _serviceProcessIdentity.ServiceInstanceId)
                throw new UnauthorizedAccessException(
                    "The O-46 recovery request is not bound to the current Windows Service process.");

            var preparedBinding = snapshot.PreparedRecord.Payload.ClientBinding;
            if (!currentBinding.IsSameWindowsLogonSession(preparedBinding))
                throw new UnauthorizedAccessException(
                    "The O-46 PREPARED transition can be recovered only by the exact original Windows logon session.");

            // Owner-approved cold recovery is narrowly available only after the
            // immutable owner Claim has reached PREPARED_FOR_CLAIM (or its
            // post-Claim terminal payload). A new service process may finish
            // that exact journal transition only for the same SID/LUID/session.
            // PREPARED_FOR_ISSUE and ISSUED remain bound to their original process.
            if (readOnlyInspection)
            {
                if (snapshot.PreparedRecord.Payload.Phase is O46BootstrapJournalPhase.PreparedForClaim or O46BootstrapJournalPhase.Claimed)
                    throw new O46BootstrapRecoveryActionRequiredException();
                throw new O46BootstrapRecoveryNotAvailableException();
            }

            if (allowColdRecovery &&
                snapshot.PreparedRecord.Payload.Phase is not (
                    O46BootstrapJournalPhase.PreparedForClaim or O46BootstrapJournalPhase.Claimed))
            {
                throw new O46BootstrapRecoveryNotAvailableException();
            }

            if (currentBinding.ServiceInstanceId != preparedBinding.ServiceInstanceId &&
                snapshot.PreparedRecord.Payload.Phase is not (
                    O46BootstrapJournalPhase.PreparedForClaim or O46BootstrapJournalPhase.Claimed))
            {
                throw new O46BootstrapSuspendedAfterServiceRestartException(
                    "Only an owner-claim PREPARED transition is eligible for cold recovery after a service restart.");
            }

            if (!allowColdRecovery &&
                snapshot.PreparedRecord.Payload.Phase is O46BootstrapJournalPhase.PreparedForClaim or O46BootstrapJournalPhase.Claimed)
            {
                throw new O46BootstrapRecoveryActionRequiredException();
            }

            // Only after the server-captured SID + AuthenticationId/LUID +
            // Terminal Services SessionId match may recovery touch the TPM counter
            // or finalize the durable PREPARED Journal file.
            if (pendingDecision.Disposition == O46JournalRecoveryDisposition.RetryExactPendingTransition)
            {
                for (var attempt = 0; attempt < 2; attempt++)
                {
                    pendingDecision = await _store.IncrementPendingCounterOnceAsync(cancellationToken);
                    if (pendingDecision.Disposition != O46JournalRecoveryDisposition.RetryExactPendingTransition)
                        break;
                }
            }

            if (pendingDecision.Disposition != O46JournalRecoveryDisposition.FinalizeExactPreparedRecord)
            {
                throw new InvalidDataException(
                    $"The O-46 pending Journal transition cannot be reconciled safely: {pendingDecision.Reason}");
            }

            await _store.FinalizePreparedAsync(cancellationToken);
            snapshot = await _store.ReadSnapshotAsync(cancellationToken);
        }

        var decision = O46JournalRecoveryClassifier.Classify(snapshot.Recovery);
        if (decision.Disposition != O46JournalRecoveryDisposition.Healthy ||
            snapshot.PreparedRecord is not null)
        {
            throw new InvalidDataException(
                $"The O-46 Journal is not in a healthy committed state: {decision.Reason}");
        }

        return snapshot.LatestCommittedRecord
            ?? throw new InvalidDataException("The O-46 Journal has no authenticated latest COMMITTED payload.");
    }

    public async Task InitializeAsync(
        O46JournalPayload initialPayload,
        CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(initialPayload);
        initialPayload.Validate();
        if (initialPayload.InstallationId != _installationId ||
            initialPayload.ClientBinding.ServiceInstanceId != _serviceProcessIdentity.ServiceInstanceId ||
            initialPayload.Phase != O46BootstrapJournalPhase.PreparedForIssue ||
            initialPayload.ReceiptId is not null)
        {
            throw new InvalidDataException("The O-46 genesis payload must be a fresh PreparedForIssue operation for this installation.");
        }

        var genesis = _codec.Protect(
            0,
            O46JournalRecordState.Committed,
            O46JournalConstants.GenesisPreviousHash,
            initialPayload);
        await _store.CreateGenesisAsync(genesis, cancellationToken);
    }

    public async Task AppendAsync(
        O46JournalPayload payload,
        CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(payload);
        payload.Validate();
        if (payload.InstallationId != _installationId)
            throw new InvalidDataException("The O-46 Journal transition belongs to another installation.");

        // Append is reached only after the Coordinator verifies a fresh
        // server-captured Pipe token. Ordinary transitions require the exact
        // original ServiceInstanceId. The sole cross-process exception is the
        // owner-approved PREPARED_FOR_CLAIM -> PREPARED_FOR_ISSUE replacement,
        // whose payload is rebound to this current service and exact same
        // SID/LUID/Terminal-Services session after NOT_COMMITTED_REVOKED.
        payload.ClientBinding.Validate();
        if (payload.ClientBinding.ServiceInstanceId != _serviceProcessIdentity.ServiceInstanceId)
            throw new O46BootstrapSuspendedAfterServiceRestartException(
                "The O-46 Journal operation belongs to a previous Windows Service process and remains suspended.");

        var snapshot = await _store.ReadSnapshotAsync(cancellationToken);
        var decision = O46JournalRecoveryClassifier.Classify(snapshot.Recovery);

        if (decision.Disposition == O46JournalRecoveryDisposition.Healthy)
        {
            var latest = snapshot.LatestCommittedRecord
                ?? throw new InvalidDataException("The O-46 Journal has no committed anchor for a new transition.");

            // Idempotent success when a previous call committed the exact payload
            // but its caller did not receive the final acknowledgement.
            if (latest.Payload == payload && snapshot.PreparedRecord is null)
                return;

            if (snapshot.PreparedRecord is not null || latest.Metadata.Sequence == long.MaxValue)
                throw new InvalidDataException("The O-46 Journal cannot start another transition from its current state.");

            var prepared = _codec.Protect(
                checked(latest.Metadata.Sequence + 1),
                O46JournalRecordState.Prepared,
                latest.Metadata.RecordHash,
                payload);
            await _store.PublishPreparedAsync(prepared, cancellationToken);

            // Re-read and classify the exact persisted bytes before asking the
            // TPM to advance. No second payload can be substituted here.
            snapshot = await _store.ReadSnapshotAsync(cancellationToken);
            decision = O46JournalRecoveryClassifier.Classify(snapshot.Recovery);
        }

        if (snapshot.PreparedRecord is null || snapshot.PreparedRecord.Payload != payload)
            throw new InvalidDataException("The O-46 Journal contains no exact authenticated pending payload for this transition.");

        if (decision.Disposition == O46JournalRecoveryDisposition.RetryExactPendingTransition)
        {
            // A retry is permitted only after the Journal reader proved that the
            // authoritative counter did not advance for the exact PREPARED bytes.
            for (var attempt = 0; attempt < 2; attempt++)
            {
                decision = await _store.IncrementPendingCounterOnceAsync(cancellationToken);
                if (decision.Disposition == O46JournalRecoveryDisposition.FinalizeExactPreparedRecord)
                    break;
                if (decision.Disposition != O46JournalRecoveryDisposition.RetryExactPendingTransition)
                    throw new InvalidDataException("The O-46 TPM counter no longer authorizes this exact pending transition.");
            }
        }

        if (decision.Disposition != O46JournalRecoveryDisposition.FinalizeExactPreparedRecord)
            throw new IOException("The O-46 PREPARED Journal transition remains pending; no new payload may be issued.");

        await _store.FinalizePreparedAsync(cancellationToken);
    }
}

/// <summary>Only the values that the operator must actually provide for the first Owner.</summary>
public sealed record O46InitialProductOwnerInput(
    string Username,
    string Password);

/// <summary>IdentityAccess-owned, installation-scoped defaults for the initial Owner profile.</summary>
public static class O46OwnerBootstrapProfileDefaults
{
    public const string DisplayName = "مدیر";
    private const string RecoveryDomain = "recovery.mdgsm.invalid";

    public static string CreateRecoveryEmail(Guid installationId)
    {
        if (installationId == Guid.Empty)
            throw new ArgumentException("The installation identifier is required for the Owner recovery alias.", nameof(installationId));
        var address = $"owner+{installationId:N}@{RecoveryDomain}";
        if (!EmailAddressPolicy.IsSingleMailboxAddress(address))
            throw new InvalidOperationException("The generated application-owned Owner recovery alias is invalid.");
        return address;
    }
}

/// <summary>
/// Owns the one-time raw Challenge buffer returned to the local pipe dispatcher.
/// The dispatcher must dispose this object after the response frame has been
/// written (or when delivery fails); Dispose zeroes the Challenge bytes.
/// </summary>
public sealed class O46IssuedChallenge : IDisposable
{
    private byte[]? _rawChallenge;

    internal O46IssuedChallenge(
        Guid setupOperationId,
        Guid challengeId,
        DateTime expiresAtUtc,
        byte[] rawChallenge)
    {
        SetupOperationId = setupOperationId;
        ChallengeId = challengeId;
        ExpiresAtUtc = expiresAtUtc;
        _rawChallenge = rawChallenge ?? throw new ArgumentNullException(nameof(rawChallenge));
    }

    public Guid SetupOperationId { get; }
    public Guid ChallengeId { get; }
    public DateTime ExpiresAtUtc { get; }

    public ReadOnlyMemory<byte> RawChallenge =>
        _rawChallenge ?? throw new ObjectDisposedException(nameof(O46IssuedChallenge));

    public void Dispose()
    {
        var challenge = Interlocked.Exchange(ref _rawChallenge, null);
        if (challenge is not null)
            CryptographicOperations.ZeroMemory(challenge);
    }
}

/// <summary>
/// Executes initial Product Owner Issue/Claim within one authenticated Windows
/// logon session. Cold recovery is a separate explicit operation and may cross a
/// service restart only under the exact original Windows logon session. It is not wired
/// to HTTP or registered in the production Host until the reserved PostgreSQL
/// routines and the TPM/CNG deployment gates have been independently proven.
/// </summary>
public sealed record O46OwnerBootstrapStartResult(
    O46IssuedChallenge? Challenge,
    O46ClaimOwnerResult? Claim);

public enum O46OwnerBootstrapRecoveryStatus
{
    NoRecoveryRequired,
    RecoveryRequired,
    RecoveryNotAvailable
}

public interface IO46OwnerBootstrapApplication
{
    Task<O46OwnerBootstrapRecoveryStatus> InspectRecoveryStatusAsync(
        WindowsLogonSessionBinding clientBinding,
        CancellationToken cancellationToken = default) =>
        Task.FromResult(O46OwnerBootstrapRecoveryStatus.NoRecoveryRequired);

    Task<O46IssuedChallenge> IssueInitialOwnerAsync(
        O46InitialProductOwnerInput input,
        WindowsLogonSessionBinding clientBinding,
        CancellationToken cancellationToken = default);

    async Task<O46OwnerBootstrapStartResult> ResumeInitialOwnerAsync(
        O46InitialProductOwnerInput input,
        WindowsLogonSessionBinding clientBinding,
        CancellationToken cancellationToken = default)
    {
        var challenge = await IssueInitialOwnerAsync(input, clientBinding, cancellationToken);
        return new O46OwnerBootstrapStartResult(challenge, null);
    }

    Task<O46OwnerBootstrapStartResult> RecoverInitialOwnerAsync(
        WindowsLogonSessionBinding clientBinding,
        CancellationToken cancellationToken = default) =>
        Task.FromResult(new O46OwnerBootstrapStartResult(null, null));

    Task<O46ClaimOwnerResult> ClaimInitialOwnerAsync(
        Guid challengeId,
        byte[] rawChallenge,
        WindowsLogonSessionBinding clientBinding,
        CancellationToken cancellationToken = default);
}

public sealed class O46InitialProductOwnerBootstrapCoordinator(
    IO46OwnerBootstrapJournal journal,
    IO46OwnerBootstrapRoutinePort routines,
    IPasswordHasher passwordHasher,
    O46ServiceProcessIdentity serviceProcessIdentity,
    Guid installationId,
    Guid? setupOperationId = null) : IO46OwnerBootstrapApplication
{
    private readonly IO46OwnerBootstrapJournal _journal =
        journal ?? throw new ArgumentNullException(nameof(journal));
    private readonly IO46OwnerBootstrapRoutinePort _routines =
        routines ?? throw new ArgumentNullException(nameof(routines));
    private readonly IPasswordHasher _passwordHasher =
        passwordHasher ?? throw new ArgumentNullException(nameof(passwordHasher));
    private readonly O46ServiceProcessIdentity _serviceProcessIdentity =
        serviceProcessIdentity ?? throw new ArgumentNullException(nameof(serviceProcessIdentity));
    private readonly Guid _installationId = installationId != Guid.Empty
        ? installationId
        : throw new ArgumentException("The O-46 installation identifier is required.", nameof(installationId));
    private readonly Guid _setupOperationId = ValidateSetupOperationId(setupOperationId ?? Guid.CreateVersion7());

    private static Guid ValidateSetupOperationId(Guid value)
    {
        var text = value.ToString("D");
        if (value == Guid.Empty || text[14] != '7' || text[19] is not ('8' or '9' or 'a' or 'b'))
            throw new ArgumentException("The installer-owned SetupOperationId must be RFC 9562 UUIDv7.", nameof(value));
        return value;
    }

    private void ValidateOperationIdentity(O46JournalPayload payload)
    {
        if (payload.InstallationId != _installationId || payload.SetupOperationId != _setupOperationId)
            throw new InvalidDataException("The O-46 Journal operation does not match the installer-owned InstallationId and SetupOperationId.");
    }

    public async Task<O46OwnerBootstrapRecoveryStatus> InspectRecoveryStatusAsync(
        WindowsLogonSessionBinding clientBinding,
        CancellationToken cancellationToken = default)
    {
        clientBinding.Validate();
        ValidateCurrentProcessBinding(clientBinding);
        var existing = await _journal.ReadLatestCommittedAsync(
            cancellationToken, clientBinding, readOnlyInspection: true);
        if (existing is null)
            return O46OwnerBootstrapRecoveryStatus.NoRecoveryRequired;

        var payload = existing.Payload;
        ValidateOperationIdentity(payload);
        ValidateColdRecoveryContinuation(clientBinding, payload.ClientBinding);
        return payload.Phase is O46BootstrapJournalPhase.PreparedForClaim or O46BootstrapJournalPhase.Claimed
            ? O46OwnerBootstrapRecoveryStatus.RecoveryRequired
            : O46OwnerBootstrapRecoveryStatus.RecoveryNotAvailable;
    }

    public async Task<O46OwnerBootstrapStartResult> ResumeInitialOwnerAsync(
        O46InitialProductOwnerInput input,
        WindowsLogonSessionBinding clientBinding,
        CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(input);
        clientBinding.Validate();
        ValidateCurrentProcessBinding(clientBinding);

        var existing = await _journal.ReadLatestCommittedAsync(cancellationToken, clientBinding);
        if (existing is null)
        {
            var firstChallenge = await IssueInitialOwnerAsync(input, clientBinding, cancellationToken);
            return new O46OwnerBootstrapStartResult(firstChallenge, null);
        }

        var payload = existing.Payload;
        ValidateOperationIdentity(payload);
        if (payload.Phase is O46BootstrapJournalPhase.PreparedForClaim or O46BootstrapJournalPhase.Claimed)
        {
            ValidateColdRecoveryContinuation(clientBinding, payload.ClientBinding);
            throw new O46BootstrapRecoveryActionRequiredException();
        }

        ValidateContinuation(clientBinding, payload.ClientBinding);
        if (payload.Phase is O46BootstrapJournalPhase.PreparedForIssue or O46BootstrapJournalPhase.Issued)
        {
            var challenge = await ReissueExistingOwnerChallengeAsync(
                input, clientBinding, payload, cancellationToken);
            return new O46OwnerBootstrapStartResult(challenge, null);
        }

        throw new InvalidOperationException("The O-46 operation is not in a recoverable pre-owner or committed state.");
    }

    // Sole cold-recovery entry point; ordinary Issue/Claim paths cannot invoke this transition.
    public async Task<O46OwnerBootstrapStartResult> RecoverInitialOwnerAsync(
        WindowsLogonSessionBinding clientBinding,
        CancellationToken cancellationToken = default)
    {
        clientBinding.Validate();
        ValidateCurrentProcessBinding(clientBinding);

        var existing = await _journal.ReadLatestCommittedAsync(
            cancellationToken, clientBinding, allowColdRecovery: true);
        if (existing is null)
            return new O46OwnerBootstrapStartResult(null, null);

        var payload = existing.Payload;
        ValidateOperationIdentity(payload);
        ValidateColdRecoveryContinuation(clientBinding, payload.ClientBinding);
        if (payload.Phase is not (O46BootstrapJournalPhase.PreparedForClaim or O46BootstrapJournalPhase.Claimed))
            throw new O46BootstrapRecoveryNotAvailableException();

        var fingerprint = Convert.FromHexString(payload.ClaimRequestFingerprint);
        try
        {
            var probe = new O46ClaimOwnerRequest(
                payload.InstallationId,
                payload.SetupOperationId,
                payload.ChallengeId,
                clientBinding.UserSid,
                payload.Purpose,
                null,
                payload.AccountId,
                payload.Username,
                payload.PasswordHash,
                payload.DisplayName,
                payload.Email,
                fingerprint);

            O46ClaimOwnerResult recovery;
            try
            {
                recovery = await _routines.ClaimAsync(probe, cancellationToken);
            }
            catch (O46CommitOutcomeUnknownException)
            {
                // Retry only the exact immutable idempotent request, never a new Claim.
                recovery = await _routines.ClaimAsync(probe, cancellationToken);
            }

            if (recovery.AccountId != payload.AccountId)
                throw new InvalidDataException("O-46 cold recovery returned a different AccountId.");

            if (recovery.Outcome == "COMMITTED_MATCH")
            {
                if (recovery.ReceiptId is null || recovery.ReceiptId == Guid.Empty ||
                    recovery.ReceiptId != payload.SetupOperationId)
                    throw new InvalidDataException("O-46 cold recovery returned an invalid immutable ReceiptId.");

                if (payload.Phase == O46BootstrapJournalPhase.Claimed)
                {
                    if (payload.ReceiptId != recovery.ReceiptId)
                        throw new InvalidDataException("O-46 cold recovery ReceiptId differs from the immutable Journal receipt.");
                }
                else
                {
                    await _journal.AppendAsync(payload with
                    {
                        ClientBinding = clientBinding,
                        Phase = O46BootstrapJournalPhase.Claimed,
                        ReceiptId = recovery.ReceiptId
                    }, cancellationToken);
                }

                return new O46OwnerBootstrapStartResult(null, recovery);
            }

            if (recovery.Outcome != "NOT_COMMITTED_REVOKED" ||
                recovery.ReceiptId is not null ||
                payload.Phase == O46BootstrapJournalPhase.Claimed)
                throw new InvalidDataException("O-46 cold recovery returned an unsupported or conflicting database state.");

            var replacement = await IssueReplacementAfterColdRecoveryAsync(
                clientBinding, payload, cancellationToken);
            return new O46OwnerBootstrapStartResult(replacement, null);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(fingerprint);
        }
    }

    private async Task<O46IssuedChallenge> IssueReplacementAfterColdRecoveryAsync(
        WindowsLogonSessionBinding clientBinding,
        O46JournalPayload existing,
        CancellationToken cancellationToken)
    {
        var challengeRequestId = Guid.CreateVersion7();
        var challengeId = Guid.CreateVersion7();
        var rawChallenge = RandomNumberGenerator.GetBytes(32);
        var challengeDigest = SHA256.HashData(rawChallenge);
        try
        {
            var issueFingerprint = O46RequestFingerprint.CreateIssue(
                existing.InstallationId,
                existing.SetupOperationId,
                challengeRequestId,
                challengeId,
                clientBinding.UserSid,
                existing.Purpose,
                challengeDigest,
                existing.ContractVersion);
            var replacement = existing with
            {
                ChallengeRequestId = challengeRequestId,
                ChallengeId = challengeId,
                IssueRequestFingerprint = issueFingerprint,
                ClientBinding = clientBinding,
                Phase = O46BootstrapJournalPhase.PreparedForIssue,
                ReceiptId = null
            };

            await _journal.AppendAsync(replacement, cancellationToken);
            return await IssuePreparedChallengeAsync(
                replacement, rawChallenge, challengeDigest, cancellationToken);
        }
        catch
        {
            CryptographicOperations.ZeroMemory(rawChallenge);
            CryptographicOperations.ZeroMemory(challengeDigest);
            throw;
        }
    }

    public async Task<O46IssuedChallenge> IssueInitialOwnerAsync(
        O46InitialProductOwnerInput input,
        WindowsLogonSessionBinding clientBinding,
        CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(input);
        clientBinding.Validate();
        ValidateCurrentProcessBinding(clientBinding);

        var existing = await _journal.ReadLatestCommittedAsync(cancellationToken, clientBinding);
        if (existing is not null)
        {
            ValidateOperationIdentity(existing.Payload);
            return await ReissueExistingOwnerChallengeAsync(
                input, clientBinding, existing.Payload, cancellationToken);
        }

        ValidateNewOwnerInput(input);
        var username = Username.Parse(input.Username).NormalizedValue;
        var displayName = O46OwnerBootstrapProfileDefaults.DisplayName;
        var email = O46OwnerBootstrapProfileDefaults.CreateRecoveryEmail(_installationId);
        var passwordHashVersion = _passwordHasher.CurrentVersion;
        if (passwordHashVersion != O46JournalPayload.CurrentPasswordHashVersion)
            throw new InvalidOperationException("The configured IdentityAccess password hasher is not compatible with the fixed O-46 v1 Claim contract.");

        var passwordHash = _passwordHasher.Hash(input.Password);
        if (string.IsNullOrWhiteSpace(passwordHash))
            throw new InvalidOperationException("The IdentityAccess password hasher returned an empty encoded hash.");

        var setupOperationId = _setupOperationId;
        var challengeRequestId = Guid.CreateVersion7();
        var challengeId = Guid.CreateVersion7();
        var accountId = AccountId.New().Value;
        var rawChallenge = RandomNumberGenerator.GetBytes(32);
        var challengeDigest = SHA256.HashData(rawChallenge);

        try
        {
            var issueFingerprint = O46RequestFingerprint.CreateIssue(
                _installationId, setupOperationId, challengeRequestId, challengeId,
                clientBinding.UserSid, O46JournalPayload.CurrentPurpose,
                challengeDigest, O46JournalPayload.CurrentContractVersion);

            var claimFingerprint = O46RequestFingerprint.CreateClaim(
                _installationId, setupOperationId, accountId, username,
                displayName, email, passwordHash, passwordHashVersion);

            var payload = new O46JournalPayload(
                _installationId,
                setupOperationId,
                challengeRequestId,
                challengeId,
                O46JournalPayload.CurrentContractVersion,
                O46JournalPayload.CurrentPurpose,
                issueFingerprint,
                claimFingerprint,
                accountId,
                username,
                passwordHash,
                passwordHashVersion,
                displayName,
                email,
                clientBinding,
                O46BootstrapJournalPhase.PreparedForIssue,
                null);

            // The Genesis record permanently binds this InstallationId to one
            // SetupOperationId, AccountId and final password hash. Reissue below
            // never creates a second owner operation or re-hashes the password.
            await _journal.InitializeAsync(payload, cancellationToken);
            return await IssuePreparedChallengeAsync(
                payload, rawChallenge, challengeDigest, cancellationToken);
        }
        catch
        {
            CryptographicOperations.ZeroMemory(rawChallenge);
            CryptographicOperations.ZeroMemory(challengeDigest);
            throw;
        }
    }

    private async Task<O46IssuedChallenge> ReissueExistingOwnerChallengeAsync(
        O46InitialProductOwnerInput input,
        WindowsLogonSessionBinding clientBinding,
        O46JournalPayload existing,
        CancellationToken cancellationToken)
    {
        ValidateContinuation(clientBinding, existing.ClientBinding);

        if (existing.Phase is not (
            O46BootstrapJournalPhase.PreparedForIssue or O46BootstrapJournalPhase.Issued) ||
            existing.ReceiptId is not null)
        {
            throw new InvalidOperationException(
                "A new O-46 Challenge cannot be issued after Claim preparation or owner creation.");
        }

        ValidateNewOwnerInput(input);
        var username = Username.Parse(input.Username).NormalizedValue;
        if (!string.Equals(username, existing.Username, StringComparison.Ordinal))
        {
            throw new UnauthorizedAccessException(
                "A replacement O-46 Challenge must preserve the original Product Owner username.");
        }

        // Keep the persisted profile and v1 Claim fingerprint unchanged when
        // reconciling older Journal records created before these defaults existed.

        if (_passwordHasher.CurrentVersion != existing.PasswordHashVersion ||
            !_passwordHasher.Verify(existing.PasswordHash, input.Password))
        {
            throw new UnauthorizedAccessException(
                "A replacement O-46 Challenge requires the original Product Owner password; credentials cannot be changed during reissue.");
        }

        var challengeRequestId = Guid.CreateVersion7();
        var challengeId = Guid.CreateVersion7();
        var rawChallenge = RandomNumberGenerator.GetBytes(32);
        var challengeDigest = SHA256.HashData(rawChallenge);

        try
        {
            var issueFingerprint = O46RequestFingerprint.CreateIssue(
                existing.InstallationId,
                existing.SetupOperationId,
                challengeRequestId,
                challengeId,
                clientBinding.UserSid,
                existing.Purpose,
                challengeDigest,
                existing.ContractVersion);

            // A lost or undelivered raw Challenge is never reconstructed from its
            // digest. Instead, the same owner operation receives a new request ID
            // and ChallengeId. The Issue routine revokes the prior unconsumed
            // verifier and stores only this replacement digest.
            var replacement = existing with
            {
                ChallengeRequestId = challengeRequestId,
                ChallengeId = challengeId,
                IssueRequestFingerprint = issueFingerprint,
                Phase = O46BootstrapJournalPhase.PreparedForIssue,
                ReceiptId = null
            };

            await _journal.AppendAsync(replacement, cancellationToken);
            return await IssuePreparedChallengeAsync(
                replacement, rawChallenge, challengeDigest, cancellationToken);
        }
        catch
        {
            CryptographicOperations.ZeroMemory(rawChallenge);
            CryptographicOperations.ZeroMemory(challengeDigest);
            throw;
        }
    }

    private async Task<O46IssuedChallenge> IssuePreparedChallengeAsync(
        O46JournalPayload payload,
        byte[] rawChallenge,
        byte[] challengeDigest,
        CancellationToken cancellationToken)
    {
        byte[]? issueFingerprintBytes = null;
        try
        {
            issueFingerprintBytes = Convert.FromHexString(payload.IssueRequestFingerprint);
            var request = new O46IssueChallengeRequest(
                payload.InstallationId,
                payload.SetupOperationId,
                payload.ChallengeRequestId,
                payload.ChallengeId,
                payload.ClientBinding.UserSid,
                payload.Purpose,
                challengeDigest,
                issueFingerprintBytes);

            O46IssueChallengeResult result;
            try
            {
                result = await _routines.IssueAsync(request, cancellationToken);
            }
            catch (O46CommitOutcomeUnknownException)
            {
                // Retry only the exact same request while the raw Challenge is
                // still held in this process. If its result remains unknown, a
                // later call uses a new ChallengeRequestId and safely supersedes
                // the prior unconsumed verifier.
                result = await _routines.IssueAsync(request, cancellationToken);
            }

            var now = DateTime.UtcNow;
            if (result.ChallengeId != payload.ChallengeId ||
                result.ExpiresAtUtc == default ||
                result.ExpiresAtUtc.Kind != DateTimeKind.Utc ||
                result.ExpiresAtUtc <= now ||
                result.ExpiresAtUtc > now.AddMinutes(30) ||
                !string.Equals(result.Outcome, "ISSUED", StringComparison.Ordinal))
            {
                throw new InvalidDataException(
                    "The O-46 Issue routine returned a challenge result outside the fixed ID, expiry or exact ISSUED outcome contract.");
            }

            await _journal.AppendAsync(
                payload with { Phase = O46BootstrapJournalPhase.Issued },
                cancellationToken);

            var issued = new O46IssuedChallenge(
                payload.SetupOperationId,
                payload.ChallengeId,
                result.ExpiresAtUtc,
                rawChallenge);
            // Transfer ownership to the disposable response object.
            rawChallenge = Array.Empty<byte>();
            return issued;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(rawChallenge);
            CryptographicOperations.ZeroMemory(challengeDigest);
            if (issueFingerprintBytes is not null)
                CryptographicOperations.ZeroMemory(issueFingerprintBytes);
        }
    }

    private static void ValidateNewOwnerInput(O46InitialProductOwnerInput input)
    {
        if (!PasswordPolicy.IsValid(input.Password))
            throw new ArgumentException("The initial Product Owner password does not meet the IdentityAccess password policy.", nameof(input));

    }

    public async Task<O46ClaimOwnerResult> ClaimInitialOwnerAsync(
        Guid challengeId,
        byte[] rawChallenge,
        WindowsLogonSessionBinding clientBinding,
        CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(rawChallenge);

        byte[]? fingerprintBytes = null;
        try
        {
            // Validate and derive the challenge proof before advancing the durable
            // Journal. Invalid requests must not move Issued -> PreparedForClaim.
            if (rawChallenge.Length != 32)
                throw new UnauthorizedAccessException("The O-46 raw Challenge must be exactly 32 bytes.");

            clientBinding.Validate();
            ValidateCurrentProcessBinding(clientBinding);

            var committed = await _journal.ReadLatestCommittedAsync(cancellationToken, clientBinding)
                ?? throw new InvalidOperationException("No O-46 initial-owner Issue operation exists for this installation.");
            var payload = committed.Payload;
            ValidateOperationIdentity(payload);

            ValidateContinuation(clientBinding, payload.ClientBinding);
            if (challengeId == Guid.Empty || challengeId != payload.ChallengeId)
                throw new UnauthorizedAccessException("The O-46 ChallengeId does not match the immutable installation operation.");

            var alreadyClaimed = payload.Phase == O46BootstrapJournalPhase.Claimed;
            if (payload.Phase == O46BootstrapJournalPhase.Issued)
            {
                payload = payload with { Phase = O46BootstrapJournalPhase.PreparedForClaim };
                await _journal.AppendAsync(payload, cancellationToken);
            }
            else if (payload.Phase != O46BootstrapJournalPhase.PreparedForClaim && !alreadyClaimed)
            {
                throw new InvalidOperationException("The O-46 operation is not in an Issued, PreparedForClaim or Claimed state.");
            }
            fingerprintBytes = Convert.FromHexString(payload.ClaimRequestFingerprint);
            var request = new O46ClaimOwnerRequest(
                payload.InstallationId,
                payload.SetupOperationId,
                payload.ChallengeId,
                clientBinding.UserSid,
                payload.Purpose,
                rawChallenge,
                payload.AccountId,
                payload.Username,
                payload.PasswordHash,
                payload.DisplayName,
                payload.Email,
                fingerprintBytes);

            O46ClaimOwnerResult result;
            try
            {
                result = await _routines.ClaimAsync(request, cancellationToken);
            }
            catch (O46CommitOutcomeUnknownException)
            {
                // The exact final password hash and fingerprint are reused.
                // No password is re-hashed and no new AccountId is generated.
                result = await _routines.ClaimAsync(request, cancellationToken);
            }

            if (result.AccountId != payload.AccountId || result.ReceiptId is null ||
                result.ReceiptId == Guid.Empty || result.ReceiptId != payload.SetupOperationId ||
                result.Outcome is not ("CLAIMED_NOW" or "COMMITTED_MATCH"))
            {
                throw new InvalidDataException("The O-46 Claim routine returned a result that conflicts with the immutable owner operation or exact success-outcome contract.");
            }

            if (alreadyClaimed)
            {
                if (payload.ReceiptId != result.ReceiptId)
                    throw new InvalidDataException("An exact replay of a claimed O-46 operation returned a different ReceiptId.");
            }
            else
            {
                await _journal.AppendAsync(
                    payload with
                    {
                        Phase = O46BootstrapJournalPhase.Claimed,
                        ReceiptId = result.ReceiptId
                    },
                    cancellationToken);
            }

            return result;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(rawChallenge);
            if (fingerprintBytes is not null)
                CryptographicOperations.ZeroMemory(fingerprintBytes);
        }
    }

    private void ValidateCurrentProcessBinding(WindowsLogonSessionBinding binding)
    {
        if (binding.ServiceInstanceId != _serviceProcessIdentity.ServiceInstanceId)
            throw new UnauthorizedAccessException("The O-46 request is not bound to the current Windows Service process.");
    }

    private void ValidateColdRecoveryContinuation(
        WindowsLogonSessionBinding current,
        WindowsLogonSessionBinding original)
    {
        // Product Owner decision MDG-SECURITY-O46-COLD-RECOVERY-OWNER-DECISION-001
        // explicitly authorizes recovery of PREPARED_FOR_CLAIM across service
        // process restart, but only within the exact original Windows logon
        // session. The current binding must still be captured by this service.
        ValidateCurrentProcessBinding(current);
        if (!current.IsSameWindowsLogonSession(original))
            throw new UnauthorizedAccessException(
                "O-46 cold recovery requires the exact original SID, AuthenticationId/LUID and Terminal Services SessionId.");
    }

    private void ValidateContinuation(
        WindowsLogonSessionBinding current,
        WindowsLogonSessionBinding original)
    {
        // A continuation is valid only within the exact service process and the
        // exact Windows logon session that created the immutable Journal genesis.
        ValidateCurrentProcessBinding(current);
        if (current.ServiceInstanceId != original.ServiceInstanceId)
            throw new O46BootstrapSuspendedAfterServiceRestartException(
                "The O-46 operation belongs to a previous Windows Service process and remains suspended.");

        if (!current.IsExactContinuationOf(original))
            throw new UnauthorizedAccessException("The O-46 operation must continue from the exact original Windows logon session and service process.");
    }


}

public sealed class O46BootstrapSuspendedAfterServiceRestartException(string message)
    : InvalidOperationException(message);
public sealed class O46BootstrapRecoveryNotAvailableException : InvalidOperationException
{
    public O46BootstrapRecoveryNotAvailableException()
        : base("O-46 explicit cold recovery is available only for a pending or committed owner Claim transition.")
    {
    }
}

public sealed class O46BootstrapRecoveryActionRequiredException : InvalidOperationException
{
    public O46BootstrapRecoveryActionRequiredException()
        : base("O-46 cold recovery requires an explicit local Product Owner action in the Desktop Wizard.")
    {
    }
}


