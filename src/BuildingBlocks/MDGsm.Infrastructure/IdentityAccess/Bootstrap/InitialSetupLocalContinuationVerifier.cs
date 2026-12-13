namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

public static class InitialSetupLocalContinuationContractVersion
{
    public const string Current = "1.0";
}

public enum InitialSetupLocalContinuationStatus
{
    AuthenticatedLocalOperator = 1,
    NotBound = 2,
    Denied = 3,
    RecoveryRequired = 4,
    Unavailable = 5
}

/// <summary>
/// Opaque in-process proof that the current request has a freshly captured local
/// Windows logon identity matching the authenticated O-46 owner-claim Journal
/// and the exact Central Setup OwnerBound receipt. It is not a permission result,
/// IdentityAccess session, owner-binding DB proof or authorization to mutate data.
/// </summary>
public sealed class InitialSetupLocalContinuationProof
{
    internal InitialSetupLocalContinuationProof(
        Guid installationId,
        Guid setupOperationId,
        Guid accountId,
        Guid ownerReceiptId,
        WindowsLogonSessionBinding currentBinding)
    {
        InstallationId = installationId;
        SetupOperationId = setupOperationId;
        AccountId = accountId;
        OwnerReceiptId = ownerReceiptId;
        CurrentServiceInstanceId = currentBinding.ServiceInstanceId;
        BindingContractVersion = InitialSetupLocalContinuationContractVersion.Current;
    }

    public Guid InstallationId { get; }
    public Guid SetupOperationId { get; }
    public Guid AccountId { get; }
    public Guid OwnerReceiptId { get; }
    public Guid CurrentServiceInstanceId { get; }
    public string BindingContractVersion { get; }
}

public sealed record InitialSetupLocalContinuationDecision(
    InitialSetupLocalContinuationStatus Status,
    InitialSetupLocalContinuationProof? Proof,
    string ReasonCode)
{
    public bool HasAuthenticatedLocalOperator =>
        Status == InitialSetupLocalContinuationStatus.AuthenticatedLocalOperator
        && Proof is not null;
}

/// <summary>
/// Re-establishes the local operator context after the one-time O-46 Owner
/// creation Pipe has closed. Only an authenticated one-use context emitted by
/// InitialSetupLocalContinuationPipeEndpoint is accepted. The verifier checks:
/// current ServiceInstanceId, same original Windows SID + AuthenticationId/LUID
/// + Terminal Services SessionId, immutable claimed O-46 Journal, and the exact
/// Platform OwnerBound lifecycle receipt. It never trusts Wizard data or returns
/// an exact command permission decision.
/// </summary>
public sealed class InitialSetupLocalContinuationVerifier(
    IO46OwnerBootstrapJournal journal,
    IO46OwnerBootstrapSetupReceiptWriter setupReceiptWriter,
    O46ServiceProcessIdentity serviceProcessIdentity,
    Guid installationId,
    Guid setupOperationId)
{
    private readonly IO46OwnerBootstrapJournal _journal =
        journal ?? throw new ArgumentNullException(nameof(journal));
    private readonly IO46OwnerBootstrapSetupReceiptWriter _setupReceiptWriter =
        setupReceiptWriter ?? throw new ArgumentNullException(nameof(setupReceiptWriter));
    private readonly O46ServiceProcessIdentity _serviceProcessIdentity =
        serviceProcessIdentity ?? throw new ArgumentNullException(nameof(serviceProcessIdentity));
    private readonly Guid _installationId = installationId != Guid.Empty
        ? installationId
        : throw new ArgumentException("InstallationId is required.", nameof(installationId));
    private readonly Guid _setupOperationId = setupOperationId != Guid.Empty
        ? setupOperationId
        : throw new ArgumentException("SetupOperationId is required.", nameof(setupOperationId));

    public async Task<InitialSetupLocalContinuationDecision> VerifyAsync(
        AuthenticatedLocalSetupPipeClient authenticatedClient,
        CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(authenticatedClient);
        if (!authenticatedClient.TryConsume())
            return Decision(InitialSetupLocalContinuationStatus.Denied, "local_handshake_context_already_consumed");

        if (authenticatedClient.IsExpired)
            return Decision(InitialSetupLocalContinuationStatus.Denied, "local_handshake_context_expired");

        WindowsLogonSessionBinding currentBinding;
        try
        {
            currentBinding = authenticatedClient.Binding.Validate();
        }
        catch (Exception)
        {
            return Decision(InitialSetupLocalContinuationStatus.Denied, "local_handshake_binding_invalid");
        }

        if (currentBinding.ServiceInstanceId != _serviceProcessIdentity.ServiceInstanceId)
            return Decision(InitialSetupLocalContinuationStatus.Denied, "local_handshake_service_instance_mismatch");

        try
        {
            // readOnlyInspection is essential: this verification must never
            // finalize a PREPARED O-46 transition or advance its TPM counter.
            var latest = await _journal.ReadLatestCommittedAsync(
                cancellationToken,
                currentBinding,
                readOnlyInspection: true);

            if (latest is null)
                return Decision(InitialSetupLocalContinuationStatus.NotBound, "owner_claim_journal_not_found");

            if (!latest.Metadata.AuthenticationVerified
                || latest.Metadata.State != O46JournalRecordState.Committed
                || latest.Metadata.InstallationId != _installationId
                || latest.Metadata.SetupOperationId != _setupOperationId)
            {
                return Decision(InitialSetupLocalContinuationStatus.Unavailable, "owner_claim_journal_evidence_invalid");
            }

            var payload = latest.Payload;
            if (payload.InstallationId != _installationId
                || payload.SetupOperationId != _setupOperationId
                || payload.AccountId == Guid.Empty
                || payload.Phase != O46BootstrapJournalPhase.Claimed
                || payload.ReceiptId is null
                || payload.ReceiptId == Guid.Empty
                || payload.ReceiptId.Value != _setupOperationId
                || payload.Purpose != O46JournalPayload.CurrentPurpose)
            {
                return Decision(InitialSetupLocalContinuationStatus.RecoveryRequired, "owner_claim_journal_not_terminal_or_inconsistent");
            }

            // ServiceInstanceId is expected to change after service restart.
            // The Windows logon identity must not: SID, AuthenticationId/LUID
            // and Terminal Services SessionId must all remain exactly equal.
            if (!currentBinding.IsSameWindowsLogonSession(payload.ClientBinding))
                return Decision(InitialSetupLocalContinuationStatus.Denied, "windows_logon_session_mismatch");

            var ownerReceiptCommitted = await _setupReceiptWriter.IsOwnerBoundReceiptCommittedAsync(
                payload.AccountId,
                payload.ReceiptId.Value,
                cancellationToken);

            if (!ownerReceiptCommitted)
                return Decision(InitialSetupLocalContinuationStatus.RecoveryRequired, "platform_owner_bound_receipt_missing_or_mismatched");

            return new InitialSetupLocalContinuationDecision(
                InitialSetupLocalContinuationStatus.AuthenticatedLocalOperator,
                new InitialSetupLocalContinuationProof(
                    _installationId,
                    _setupOperationId,
                    payload.AccountId,
                    payload.ReceiptId.Value,
                    currentBinding),
                "same_windows_logon_session_and_owner_bound_receipt_verified");
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (O46BootstrapRecoveryActionRequiredException)
        {
            return Decision(InitialSetupLocalContinuationStatus.RecoveryRequired, "owner_claim_recovery_action_required");
        }
        catch (O46BootstrapRecoveryNotAvailableException)
        {
            return Decision(InitialSetupLocalContinuationStatus.RecoveryRequired, "owner_claim_recovery_not_available");
        }
        catch (UnauthorizedAccessException)
        {
            return Decision(InitialSetupLocalContinuationStatus.Denied, "local_continuation_authority_denied");
        }
        catch (Exception)
        {
            // Journal corruption, missing state, I/O, or receipt lookup failure
            // never becomes a positive local-continuation result.
            return Decision(InitialSetupLocalContinuationStatus.Unavailable, "local_continuation_evidence_unavailable");
        }
    }

    private static InitialSetupLocalContinuationDecision Decision(
        InitialSetupLocalContinuationStatus status,
        string reasonCode) => new(status, null, reasonCode);
}
