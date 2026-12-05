using System.Security.Cryptography;

namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

/// <summary>
/// One-time writer for the final DPAPI-protected O-46 Runtime metadata. A
/// recovered existing file must decrypt to the exact bytes from the durable
/// Provisioning Intent; no replacement or rotation path exists.
/// </summary>
public interface IO46TpmRuntimeMetadataProvisioner
{
    void EnsureMetadata(Guid installationId, ReadOnlySpan<byte> expectedPlaintext);
}

/// <summary>
/// Windows implementation of final TPM metadata publication and exact restart
/// verification. The existing file is never overwritten.
/// </summary>
public sealed class O46WindowsDpapiRuntimeMetadataProvisioner : IO46TpmRuntimeMetadataProvisioner
{
    private readonly string _serviceName;

    public O46WindowsDpapiRuntimeMetadataProvisioner(string serviceName = "MDGsmApi")
    {
        if (!string.Equals(serviceName, "MDGsmApi", StringComparison.Ordinal))
            throw new InvalidOperationException("O-46 metadata provisioning is restricted to the approved MDGsmApi service.");
        _serviceName = serviceName;
    }

    public void EnsureMetadata(Guid installationId, ReadOnlySpan<byte> expectedPlaintext)
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("O-46 Runtime metadata provisioning requires Windows DPAPI and NTFS.");

        var directory = Path.GetFullPath(Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
            "MD-Gsm", "IdentityAccess", "O46", "Secrets", installationId.ToString("N")));
        var file = Path.Combine(directory, "tpm-auth.o46");

        O46WindowsDpapiMachineSecretStore.ProvisionOrRecoverMetadataForService(
            directory, installationId, _serviceName, expectedPlaintext);
    }
}

/// <summary>
/// Drives the recoverable TPM provisioning state machine. All irreversible TPM
/// operations occur only after a DPAPI-protected Intent has committed the
/// preceding evidence. A failed/unknown command leaves the Intent at the last
/// proven stage so a later Setup restart can reconcile by reading TPM Names.
/// </summary>
public sealed class O46TpmProvisioningCoordinator(
    Guid installationId,
    O46TpmNvCounterBinding binding,
    IO46TpmProvisioningIntentStore intentStore,
    IO46TpmProvisioningSessionFactory sessionFactory,
    IO46TpmRuntimeMetadataProvisioner metadataProvisioner)
{
    private readonly Guid _installationId = installationId != Guid.Empty
        ? installationId
        : throw new ArgumentException("The O-46 InstallationId is required.", nameof(installationId));
    private readonly O46TpmNvCounterBinding _binding =
        (binding ?? throw new ArgumentNullException(nameof(binding))).Validate();
    private readonly IO46TpmProvisioningIntentStore _intentStore =
        intentStore ?? throw new ArgumentNullException(nameof(intentStore));
    private readonly IO46TpmProvisioningSessionFactory _sessionFactory =
        sessionFactory ?? throw new ArgumentNullException(nameof(sessionFactory));
    private readonly IO46TpmRuntimeMetadataProvisioner _metadataProvisioner =
        metadataProvisioner ?? throw new ArgumentNullException(nameof(metadataProvisioner));

    /// <summary>
    /// Runs provisioning to the exact terminal metadata state, then executes
    /// the supplied durable completion-marker callback before retiring the
    /// DPAPI-protected Intent. If the callback or process fails, the terminal
    /// Intent remains available for an idempotent Setup retry.
    /// </summary>
    public void RunToCompletion(Action? markCommittedBeforeIntentRetirement = null)
    {
        if (_binding.AuthorizationMode != O46TpmNvAuthorizationMode.NvIndexAuthValue)
            throw new InvalidOperationException("O-46 provisioning requires a dedicated NV-index AuthValue binding.");

        var current = _intentStore.TryLoad(_binding);
        if (current is null)
        {
            current = O46TpmProvisioningIntent.Create(_installationId, _binding);
            try
            {
                _intentStore.Create(current, _binding);
            }
            catch
            {
                current.Dispose();
                throw;
            }
        }

        try
        {
            using var session = _sessionFactory.Open()
                ?? throw new InvalidOperationException("The O-46 TPM provisioning session factory returned null.");

            while (current.Stage != O46TpmProvisioningStage.MetadataCommitted)
            {
                switch (current.Stage)
                {
                    case O46TpmProvisioningStage.Prepared:
                        BindTransientObjectNames(session, ref current);
                        break;

                    case O46TpmProvisioningStage.ObjectsPrepared:
                        PersistSigningObject(session, ref current);
                        break;

                    case O46TpmProvisioningStage.SigningObjectPersisted:
                        PersistWrappingObject(session, ref current);
                        break;

                    case O46TpmProvisioningStage.WrappingObjectPersisted:
                        BindAndInitializeNvCounter(session, ref current);
                        break;

                    case O46TpmProvisioningStage.NvCounterBound:
                        CommitRuntimeMetadata(session, ref current);
                        break;

                    default:
                        throw new InvalidDataException("The O-46 provisioning Intent contains an unsupported or terminal state.");
                }
            }

            // This branch is also used after a crash between MetadataCommitted
            // and Intent retirement. It verifies the final on-disk bytes again
            // before deleting only the exact terminal Intent.
            CommitRuntimeMetadata(session, ref current);
            // The Setup marker is durable before the recovery Intent is
            // removed. A crash here leaves MetadataCommitted for the next run.
            markCommittedBeforeIntentRetirement?.Invoke();
            _intentStore.Retire(current.ProvisioningId, _binding);
        }
        finally
        {
            current.Dispose();
        }
    }

    private void BindTransientObjectNames(
        IO46TpmProvisioningSession session,
        ref O46TpmProvisioningIntent current)
    {
        var signingAuth = current.CopySigningAuthValue();
        var wrappingAuth = current.CopyWrappingAuthValue();
        byte[]? signingName = null;
        byte[]? wrappingName = null;
        try
        {
            signingName = session.CreateSigningObjectName(signingAuth);
            wrappingName = session.CreateWrappingObjectName(wrappingAuth);
            using var next = current.BindTransientObjectNames(_binding, signingName, wrappingName);
            CommitTransition(ref current, next);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(signingAuth);
            CryptographicOperations.ZeroMemory(wrappingAuth);
            if (signingName is not null) CryptographicOperations.ZeroMemory(signingName);
            if (wrappingName is not null) CryptographicOperations.ZeroMemory(wrappingName);
        }
    }

    private void PersistSigningObject(
        IO46TpmProvisioningSession session,
        ref O46TpmProvisioningIntent current)
    {
        EnsurePersistentSigningObject(session, current);
        using var next = current.Advance(
            O46TpmProvisioningStage.SigningObjectPersisted, _binding);
        CommitTransition(ref current, next);
    }

    private void PersistWrappingObject(
        IO46TpmProvisioningSession session,
        ref O46TpmProvisioningIntent current)
    {
        // Reconcile the signing handle again before touching the second
        // reserved handle. A changed or occupied Name remains terminal.
        EnsurePersistentSigningObject(session, current);
        EnsurePersistentWrappingObject(session, current);

        using var next = current.Advance(
            O46TpmProvisioningStage.WrappingObjectPersisted, _binding);
        CommitTransition(ref current, next);
    }

    private void BindAndInitializeNvCounter(
        IO46TpmProvisioningSession session,
        ref O46TpmProvisioningIntent current)
    {
        EnsurePersistentSigningObject(session, current);
        EnsurePersistentWrappingObject(session, current);

        var nvAuth = current.CopyNvAuthValue();
        byte[]? actualName = null;
        try
        {
            session.EnsureNvCounterExists(_binding, nvAuth);
            actualName = session.ReadNvCounterName(_binding)
                ?? throw new CryptographicException("The O-46 TPM NV counter was not present after EnsureNvCounterExists.");

            var expectedName = _binding.DecodeExpectedName();
            try
            {
                if (!CryptographicOperations.FixedTimeEquals(actualName, expectedName))
                    throw new CryptographicException("The O-46 TPM NV counter Name differs from the pre-pinned Installation binding.");
            }
            finally
            {
                CryptographicOperations.ZeroMemory(expectedName);
            }

            // No stage advancement occurs until the TPM has confirmed the
            // initialized raw value. If Increment or Read has an unknown
            // acknowledgement, this Intent stays WrappingObjectPersisted;
            // the next recovery performs another pre-Journal increment and
            // captures the newer actual raw value as the baseline.
            var rawBaseline = session.IncrementAndReadNvCounter(_binding, nvAuth);
            if (rawBaseline == 0)
                throw new CryptographicException("The O-46 TPM NV counter returned an invalid zero raw baseline after initialization.");

            using var next = current.Advance(
                O46TpmProvisioningStage.NvCounterBound,
                _binding,
                actualName,
                rawBaseline);
            CommitTransition(ref current, next);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(nvAuth);
            if (actualName is not null) CryptographicOperations.ZeroMemory(actualName);
        }
    }

    private void CommitRuntimeMetadata(
        IO46TpmProvisioningSession session,
        ref O46TpmProvisioningIntent current)
    {
        // At NvCounterBound and MetadataCommitted, both persistent handles
        // must already exist. Verify them read-only; never recreate a key after
        // the immutable NV baseline has been committed and never request OwnerAuth.
        byte[]? expectedSigningName = null;
        byte[]? expectedWrappingName = null;
        byte[]? actualSigningName = null;
        byte[]? actualWrappingName = null;
        byte[]? expectedNvName = null;
        byte[]? actualNvName = null;
        byte[]? signingName = null;
        byte[]? wrappingName = null;
        byte[]? signingAuth = null;
        byte[]? wrappingAuth = null;
        byte[]? nvAuth = null;
        byte[]? rawMetadata = null;

        try
        {
            expectedSigningName = current.CopySigningName();
            expectedWrappingName = current.CopyWrappingName();
            actualSigningName = session.ReadPersistentObjectName(
                O46TpmPersistentObjectMetadata.SigningPersistentHandle)
                ?? throw new CryptographicException("The O-46 signing object is missing after NvCounterBound; replacement/recreation is forbidden.");
            actualWrappingName = session.ReadPersistentObjectName(
                O46TpmPersistentObjectMetadata.WrappingPersistentHandle)
                ?? throw new CryptographicException("The O-46 wrapping object is missing after NvCounterBound; replacement/recreation is forbidden.");

            if (!CryptographicOperations.FixedTimeEquals(actualSigningName, expectedSigningName) ||
                !CryptographicOperations.FixedTimeEquals(actualWrappingName, expectedWrappingName))
            {
                throw new CryptographicException("An O-46 persistent TPM object Name changed after NvCounterBound.");
            }

            expectedNvName = _binding.DecodeExpectedName();
            actualNvName = session.ReadNvCounterName(_binding)
                ?? throw new CryptographicException("The O-46 TPM NV counter disappeared after its durable binding.");
            if (!CryptographicOperations.FixedTimeEquals(actualNvName, expectedNvName))
                throw new CryptographicException("The O-46 TPM NV Name changed after its durable binding.");

            signingName = expectedSigningName.ToArray();
            wrappingName = expectedWrappingName.ToArray();
            signingAuth = current.CopySigningAuthValue();
            wrappingAuth = current.CopyWrappingAuthValue();
            nvAuth = current.CopyNvAuthValue();

            var rawCounter = session.ReadNvCounter(_binding, nvAuth);
            if (rawCounter != current.NvCounterBaseline)
                throw new CryptographicException(
                    "The O-46 TPM NV counter changed after NvCounterBound but before Journal Genesis; refusing to publish a mismatched baseline.");

            // TPM Names prove the public object templates, not their secret AuthValues.
            // Execute a read-only signing/decryption challenge with each persisted
            // object before publishing metadata, so a wrong or stale authorization
            // cannot be sealed as the runtime contract.
            session.VerifySigningAuthorization(signingAuth);
            session.VerifyWrappingAuthorization(wrappingAuth);

            using var metadata = O46TpmPersistentObjectMetadata.Create(
                _installationId,
                signingName,
                signingAuth,
                wrappingName,
                wrappingAuth,
                _binding,
                current.NvCounterBaseline,
                nvAuth);

            rawMetadata = metadata.EncodeForProvisioning();
            _metadataProvisioner.EnsureMetadata(_installationId, rawMetadata);

            if (current.Stage == O46TpmProvisioningStage.NvCounterBound)
            {
                using var next = current.Advance(
                    O46TpmProvisioningStage.MetadataCommitted, _binding);
                CommitTransition(ref current, next);
            }
        }
        finally
        {
            if (expectedSigningName is not null) CryptographicOperations.ZeroMemory(expectedSigningName);
            if (expectedWrappingName is not null) CryptographicOperations.ZeroMemory(expectedWrappingName);
            if (actualSigningName is not null) CryptographicOperations.ZeroMemory(actualSigningName);
            if (actualWrappingName is not null) CryptographicOperations.ZeroMemory(actualWrappingName);
            if (expectedNvName is not null) CryptographicOperations.ZeroMemory(expectedNvName);
            if (actualNvName is not null) CryptographicOperations.ZeroMemory(actualNvName);
            if (signingName is not null) CryptographicOperations.ZeroMemory(signingName);
            if (wrappingName is not null) CryptographicOperations.ZeroMemory(wrappingName);
            if (signingAuth is not null) CryptographicOperations.ZeroMemory(signingAuth);
            if (wrappingAuth is not null) CryptographicOperations.ZeroMemory(wrappingAuth);
            if (nvAuth is not null) CryptographicOperations.ZeroMemory(nvAuth);
            if (rawMetadata is not null) CryptographicOperations.ZeroMemory(rawMetadata);
        }
    }

    private void EnsurePersistentSigningObject(
        IO46TpmProvisioningSession session,
        O46TpmProvisioningIntent intent)
    {
        var auth = intent.CopySigningAuthValue();
        var name = intent.CopySigningName();
        try { session.EnsurePersistentSigningObject(auth, name); }
        finally
        {
            CryptographicOperations.ZeroMemory(auth);
            CryptographicOperations.ZeroMemory(name);
        }
    }

    private void EnsurePersistentWrappingObject(
        IO46TpmProvisioningSession session,
        O46TpmProvisioningIntent intent)
    {
        var auth = intent.CopyWrappingAuthValue();
        var name = intent.CopyWrappingName();
        try { session.EnsurePersistentWrappingObject(auth, name); }
        finally
        {
            CryptographicOperations.ZeroMemory(auth);
            CryptographicOperations.ZeroMemory(name);
        }
    }

    private void CommitTransition(
        ref O46TpmProvisioningIntent current,
        O46TpmProvisioningIntent next)
    {
        try
        {
            _intentStore.Advance(current, next, _binding);
        }
        catch
        {
            // The store may have atomically published the next stage before a
            // lost acknowledgement. Do not mutate the caller's current object;
            // the next coordinator invocation reloads the durable truth.
            throw;
        }

        current.Dispose();
        current = CloneIntent(next);
    }

    private O46TpmProvisioningIntent CloneIntent(O46TpmProvisioningIntent intent)
    {
        var encoded = intent.Encode();
        try
        {
            return O46TpmProvisioningIntent.Decode(encoded, _installationId, _binding);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(encoded);
        }
    }
}
