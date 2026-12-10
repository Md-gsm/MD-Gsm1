using System.Buffers.Binary;
using System.IO;
using System.Runtime.Versioning;
using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

public enum O46SecurityProfileKind : byte
{
    HardwarePcpTpm = 1,
    SoftwareKsp = 2
}

/// <summary>
/// Immutable, installation-bound selection of the cryptographic provider and
/// sequence-counter assurance. SoftwareKsp is explicitly rollbackable: DPAPI
/// protects the counter at rest, but a full disk snapshot can restore it.
/// </summary>
public sealed record O46SecurityProfileState(
    int SchemaVersion,
    Guid InstallationId,
    O46SecurityProfileKind Kind,
    string ProviderName,
    O46CounterAssuranceProfile CounterAssurance,
    bool HardwareBacked,
    bool HardwareAntiRollback,
    uint? TpmNvIndex,
    string? TpmNvExpectedNameHex,
    uint? TpmNvExpectedAttributes,
    DateTimeOffset CreatedAtUtc)
{
    // Provider identifiers are persisted contract values. Keep them here as
    // platform-neutral strings so profile validation and serialization remain
    // testable on non-Windows hosts without CA1416 platform reachability.
    private const string SoftwareKspProviderName = "Microsoft Software Key Storage Provider";
    private const string HardwarePcpProviderName = "Microsoft Platform Crypto Provider";

    public const int CurrentSchemaVersion = 1;

    public static O46SecurityProfileState CreateSoftwareKsp(Guid installationId) =>
        new(
            CurrentSchemaVersion,
            installationId,
            O46SecurityProfileKind.SoftwareKsp,
            SoftwareKspProviderName,
            O46CounterAssuranceProfile.SoftwareProtectedRollbackable,
            HardwareBacked: false,
            HardwareAntiRollback: false,
            TpmNvIndex: null,
            TpmNvExpectedNameHex: null,
            TpmNvExpectedAttributes: null,
            DateTimeOffset.UtcNow);

    public static O46SecurityProfileState CreateHardwarePcpTpm(
        Guid installationId,
        O46TpmNvCounterBinding binding) =>
        new(
            CurrentSchemaVersion,
            installationId,
            O46SecurityProfileKind.HardwarePcpTpm,
            HardwarePcpProviderName,
            O46CounterAssuranceProfile.HardwareTpmAntiRollback,
            HardwareBacked: true,
            HardwareAntiRollback: true,
            binding.Validate().NvIndex,
            binding.ExpectedNvNameHex,
            binding.ExpectedAttributes,
            DateTimeOffset.UtcNow);

    public void Validate(Guid expectedInstallationId)
    {
        if (SchemaVersion != CurrentSchemaVersion ||
            InstallationId == Guid.Empty ||
            InstallationId != expectedInstallationId ||
            CreatedAtUtc == default ||
            !Enum.IsDefined(Kind))
        {
            throw new InvalidDataException(
                "The O-46 security profile schema, InstallationId, timestamp or profile kind is invalid.");
        }

        switch (Kind)
        {
            case O46SecurityProfileKind.SoftwareKsp:
                if (!string.Equals(
                        ProviderName,
                        SoftwareKspProviderName,
                        StringComparison.Ordinal) ||
                    CounterAssurance != O46CounterAssuranceProfile.SoftwareProtectedRollbackable ||
                    HardwareBacked ||
                    HardwareAntiRollback ||
                    TpmNvIndex is not null ||
                    TpmNvExpectedNameHex is not null ||
                    TpmNvExpectedAttributes is not null)
                {
                    throw new InvalidDataException(
                        "The O-46 Software KSP profile must explicitly declare software-only, rollbackable assurance.");
                }
                break;

            case O46SecurityProfileKind.HardwarePcpTpm:
                if (!string.Equals(
                        ProviderName,
                        HardwarePcpProviderName,
                        StringComparison.Ordinal) ||
                    CounterAssurance != O46CounterAssuranceProfile.HardwareTpmAntiRollback ||
                    !HardwareBacked ||
                    !HardwareAntiRollback ||
                    TpmNvIndex is null or 0 or > 0x00FFFFFF ||
                    string.IsNullOrWhiteSpace(TpmNvExpectedNameHex) ||
                    TpmNvExpectedAttributes is null or 0 ||
                    TpmNvExpectedNameHex is not { Length: 68 })
                {
                    throw new InvalidDataException(
                        "The O-46 Hardware PCP/TPM profile is missing its exact pinned TPM NV binding or hardware assurance.");
                }
                break;

            default:
                throw new InvalidDataException("The O-46 security profile kind is unsupported.");
        }
    }
}

/// <summary>
/// DPAPI LocalMachine-protected, CreateNew-only security-profile store.
/// The containing Journal directory already has the exact protected
/// SYSTEM/MDGsmApi-Service-SID DACL. The profile is published only after the
/// selected provider and counter baseline have been created and verified.
/// </summary>
[SupportedOSPlatform("windows")]
public static class O46WindowsSecurityProfileStore
{
    public const string FileName = "security-profile.o46";
    public const string ChoiceFileName = "security-profile.choice.o46";

    private static readonly byte[] Magic = Encoding.ASCII.GetBytes("MDGO46PF");
    private const byte FormatVersion = 1;
    private const int HeaderLength = 8 + 1 + 16 + sizeof(int);
    private const int MaximumProtectedBytes = 16 * 1024;
    private const int MaximumPlaintextBytes = 8 * 1024;

    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow,
        MaxDepth = 8,
        WriteIndented = false
    };

    private static readonly SecurityIdentifier SystemSid =
        new(WellKnownSidType.LocalSystemSid, null);

    public static string GetPath(string journalDirectory) =>
        Path.Combine(
            Path.GetFullPath(journalDirectory ?? throw new ArgumentNullException(nameof(journalDirectory))),
            FileName);

    public static string GetChoicePath(string journalDirectory) =>
        Path.Combine(
            Path.GetFullPath(journalDirectory ?? throw new ArgumentNullException(nameof(journalDirectory))),
            ChoiceFileName);

    /// <summary>
    /// Durably selects the only permitted O-46 provider before creating any
    /// CNG key or TPM object. Existing choice records always win over a newly
    /// detected candidate, so interrupted Setup cannot downgrade or upgrade.
    /// </summary>
    public static O46SecurityProfileState SelectOrReadProfile(
        string journalDirectory,
        Guid installationId,
        SecurityIdentifier serviceSid,
        IO46JournalDirectoryPolicy directoryPolicy,
        O46SecurityProfileKind proposedKind)
    {
        EnsureWindows();
        EnsureLocalSystem();
        ArgumentNullException.ThrowIfNull(serviceSid);
        ArgumentNullException.ThrowIfNull(directoryPolicy);
        if (installationId == Guid.Empty)
            throw new ArgumentException("The O-46 InstallationId is required.", nameof(installationId));
        if (!Enum.IsDefined(proposedKind))
            throw new ArgumentOutOfRangeException(nameof(proposedKind));

        var root = Path.GetFullPath(
            journalDirectory ?? throw new ArgumentNullException(nameof(journalDirectory)));
        directoryPolicy.ValidateRoot(root, installationId);
        var choicePath = GetChoicePath(root);
        if (File.Exists(choicePath) || Directory.Exists(choicePath))
            return ReadExistingChoice(root, installationId, serviceSid, directoryPolicy);

        // Older installations can have the final authenticated profile without
        // the newer choice file. Recover the immutable choice from that profile
        // before considering a TPM observation or a proposed provider.
        var existingProfilePath = GetPath(root);
        if (File.Exists(existingProfilePath) || Directory.Exists(existingProfilePath))
        {
            var existingProfile = ReadProfileFile(
                root, installationId, serviceSid, FileName);
            try
            {
                WriteNew(root, existingProfile, serviceSid, ChoiceFileName);
            }
            catch (IOException) when (File.Exists(choicePath))
            {
                return ReadExistingChoice(root, installationId, serviceSid, directoryPolicy);
            }

            var migratedChoice = ReadExistingChoice(
                root, installationId, serviceSid, directoryPolicy);
            EnsureExactProfile(existingProfile, migratedChoice);
            return migratedChoice;
        }

        var proposed = proposedKind switch
        {
            O46SecurityProfileKind.SoftwareKsp =>
                O46SecurityProfileState.CreateSoftwareKsp(installationId),
            O46SecurityProfileKind.HardwarePcpTpm =>
                O46SecurityProfileState.CreateHardwarePcpTpm(
                    installationId, O46TpmNvProvisioningContract.CreateDefaultBinding()),
            _ => throw new ArgumentOutOfRangeException(nameof(proposedKind))
        };

        try
        {
            WriteNew(root, proposed, serviceSid, ChoiceFileName);
        }
        catch (IOException) when (File.Exists(choicePath))
        {
            // A concurrent Setup attempt may have committed the immutable
            // choice first. Read its exact value rather than overwrite it.
            return ReadExistingChoice(root, installationId, serviceSid, directoryPolicy);
        }

        var readback = ReadExistingChoice(root, installationId, serviceSid, directoryPolicy);
        EnsureExactProfile(proposed, readback);
        return readback;
    }

    /// <summary>
    /// Reads the immutable pre-provisioning provider choice. It is not itself
    /// a usable Runtime profile until the final security-profile.o46 exists.
    /// </summary>
    public static O46SecurityProfileState ReadExistingChoice(
        string journalDirectory,
        Guid installationId,
        SecurityIdentifier serviceSid,
        IO46JournalDirectoryPolicy directoryPolicy)
    {
        EnsureWindows();
        ArgumentNullException.ThrowIfNull(serviceSid);
        ArgumentNullException.ThrowIfNull(directoryPolicy);
        if (installationId == Guid.Empty)
            throw new ArgumentException("The O-46 InstallationId is required.", nameof(installationId));

        var root = Path.GetFullPath(
            journalDirectory ?? throw new ArgumentNullException(nameof(journalDirectory)));
        directoryPolicy.ValidateRoot(root, installationId);
        return ReadProfileFile(root, installationId, serviceSid, ChoiceFileName);
    }

    /// <summary>
    /// Fresh-install provisioning for the automatically selected Software KSP
    /// profile. This operation is idempotent only for exact existing keys and a
    /// valid zero counter genesis. It never rotates keys or resets an advanced
    /// counter. It must run as LocalSystem so the key owner is stable across
    /// Setup, Repair and the LocalService runtime.
    /// </summary>
    public static O46SecurityProfileState ProvisionNewSoftwareKspProfile(
        string journalDirectory,
        Guid installationId,
        SecurityIdentifier serviceSid,
        IO46JournalDirectoryPolicy directoryPolicy)
    {
        EnsureWindows();
        EnsureLocalSystem();
        ArgumentNullException.ThrowIfNull(serviceSid);
        ArgumentNullException.ThrowIfNull(directoryPolicy);

        var root = Path.GetFullPath(
            journalDirectory ?? throw new ArgumentNullException(nameof(journalDirectory)));
        directoryPolicy.ValidateRoot(root, installationId);

        var selectedProfile = SelectOrReadProfile(
            root, installationId, serviceSid, directoryPolicy,
            O46SecurityProfileKind.SoftwareKsp);
        if (selectedProfile.Kind != O46SecurityProfileKind.SoftwareKsp)
            throw new InvalidOperationException(
                "The immutable O-46 profile choice is Hardware PCP/TPM; Software KSP provisioning is forbidden.");

        var profilePath = GetPath(root);
        if (File.Exists(profilePath))
        {
            var existing = ReadExisting(root, installationId, serviceSid, directoryPolicy);
            if (existing.Kind != O46SecurityProfileKind.SoftwareKsp)
                throw new InvalidOperationException(
                    "The installed O-46 security profile is not Software KSP; automatic downgrade or profile replacement is forbidden.");

            ValidateSoftwareResources(root, installationId, serviceSid, directoryPolicy);
            return existing;
        }

        // Each component is independently retryable. If Setup stops after one
        // key is created, the key provisioner validates and completes only the
        // missing pair. A counter retry accepts only an authenticated zero
        // baseline. The profile file is the final durable selection marker.
        _ = O46WindowsSoftwareKspJournalKeyProvisioner.ProvisionNew(
            installationId, serviceSid);
        O46WindowsSoftwareMonotonicCounter.ProvisionNew(
            root, installationId, directoryPolicy);

        var state = O46SecurityProfileState.CreateSoftwareKsp(installationId);
        WriteNew(root, state, serviceSid);
        var readback = ReadExisting(root, installationId, serviceSid, directoryPolicy);
        EnsureExactProfile(state, readback);
        ValidateSoftwareResources(root, installationId, serviceSid, directoryPolicy);
        return readback;
    }

    /// <summary>
    /// Commits the hardware profile after PCP keys, TPM persistent objects,
    /// TPM NV counter and DPAPI metadata have all been verified. This is
    /// intended as the coordinator's durable completion callback before the
    /// TPM provisioning Intent is retired.
    /// </summary>
    public static O46SecurityProfileState CommitHardwarePcpTpmProfile(
        string journalDirectory,
        Guid installationId,
        SecurityIdentifier serviceSid,
        O46TpmNvCounterBinding binding,
        IO46JournalDirectoryPolicy directoryPolicy)
    {
        EnsureWindows();
        EnsureLocalSystem();
        ArgumentNullException.ThrowIfNull(serviceSid);
        ArgumentNullException.ThrowIfNull(binding);
        ArgumentNullException.ThrowIfNull(directoryPolicy);

        var root = Path.GetFullPath(
            journalDirectory ?? throw new ArgumentNullException(nameof(journalDirectory)));
        directoryPolicy.ValidateRoot(root, installationId);
        var state = O46SecurityProfileState.CreateHardwarePcpTpm(installationId, binding);
        var selectedProfile = ReadExistingChoice(root, installationId, serviceSid, directoryPolicy);
        EnsureExactProfile(state, selectedProfile);
        var path = GetPath(root);

        if (File.Exists(path))
        {
            var existing = ReadExisting(root, installationId, serviceSid, directoryPolicy);
            EnsureExactProfile(state with { CreatedAtUtc = existing.CreatedAtUtc }, existing);
            return existing;
        }

        WriteNew(root, state, serviceSid);
        var readback = ReadExisting(root, installationId, serviceSid, directoryPolicy);
        EnsureExactProfile(state, readback);
        return readback;
    }

    /// <summary>
    /// Runtime read-only path. It verifies the DPAPI envelope, fixed profile
    /// fields, InstallationId and inherited SYSTEM/Service-SID file ACL.
    /// </summary>
    public static O46SecurityProfileState ReadExisting(
        string journalDirectory,
        Guid installationId,
        SecurityIdentifier serviceSid,
        IO46JournalDirectoryPolicy directoryPolicy)
    {
        EnsureWindows();
        ArgumentNullException.ThrowIfNull(serviceSid);
        ArgumentNullException.ThrowIfNull(directoryPolicy);
        if (installationId == Guid.Empty)
            throw new ArgumentException("The O-46 InstallationId is required.", nameof(installationId));

        var root = Path.GetFullPath(
            journalDirectory ?? throw new ArgumentNullException(nameof(journalDirectory)));
        directoryPolicy.ValidateRoot(root, installationId);
        var selectedProfile = ReadProfileFile(root, installationId, serviceSid, ChoiceFileName);
        var committedProfile = ReadProfileFile(root, installationId, serviceSid, FileName);
        EnsureExactProfile(selectedProfile, committedProfile);
        return committedProfile;
    }

    private static O46SecurityProfileState ReadProfileFile(
        string root,
        Guid installationId,
        SecurityIdentifier serviceSid,
        string fileName)
    {
        var path = Path.Combine(root, fileName);
        EnsureRegularFile(path);
        ValidateProfileFileAcl(path, serviceSid);

        byte[]? encoded = null;
        byte[]? protectedPayload = null;
        byte[]? entropy = null;
        byte[]? plaintext = null;
        try
        {
            using (var stream = new FileStream(
                       path, FileMode.Open, FileAccess.Read, FileShare.Read,
                       4096, FileOptions.SequentialScan))
            {
                if (stream.Length is < HeaderLength + 1 or > HeaderLength + MaximumProtectedBytes)
                    throw new InvalidDataException("The O-46 security profile file size is outside its fixed bounds.");
                encoded = new byte[checked((int)stream.Length)];
                stream.ReadExactly(encoded);
            }

            if (!CryptographicOperations.FixedTimeEquals(
                    encoded.AsSpan(0, Magic.Length), Magic) ||
                encoded[8] != FormatVersion ||
                new Guid(encoded.AsSpan(9, 16)) != installationId)
            {
                throw new CryptographicException(
                    "The O-46 security profile header or InstallationId binding is invalid.");
            }

            var protectedLength = BinaryPrimitives.ReadInt32LittleEndian(
                encoded.AsSpan(25, sizeof(int)));
            if (protectedLength <= 0 ||
                protectedLength > MaximumProtectedBytes ||
                encoded.Length != HeaderLength + protectedLength)
            {
                throw new InvalidDataException("The O-46 security profile payload length is invalid.");
            }

            protectedPayload = encoded.AsSpan(HeaderLength, protectedLength).ToArray();
            entropy = CreateEntropy(installationId);
            plaintext = ProtectedData.Unprotect(
                protectedPayload, entropy, DataProtectionScope.LocalMachine);
            if (plaintext.Length is <= 0 or > MaximumPlaintextBytes)
                throw new InvalidDataException("The O-46 security profile plaintext length is invalid.");

            var state = JsonSerializer.Deserialize<O46SecurityProfileState>(plaintext, JsonOptions)
                ?? throw new InvalidDataException("The O-46 security profile document is empty.");
            state.Validate(installationId);
            return state;
        }
        catch (JsonException exception)
        {
            throw new InvalidDataException("The O-46 security profile document is malformed.", exception);
        }
        finally
        {
            if (encoded is not null) CryptographicOperations.ZeroMemory(encoded);
            if (protectedPayload is not null) CryptographicOperations.ZeroMemory(protectedPayload);
            if (entropy is not null) CryptographicOperations.ZeroMemory(entropy);
            if (plaintext is not null) CryptographicOperations.ZeroMemory(plaintext);
        }
    }

    public static void ValidateSoftwareResources(
        string journalDirectory,
        Guid installationId,
        SecurityIdentifier serviceSid,
        IO46JournalDirectoryPolicy directoryPolicy)
    {
        _ = O46WindowsSoftwareKspJournalKeyProvisioner.ValidateExisting(
            installationId, serviceSid);
        var counter = new O46WindowsSoftwareMonotonicCounter(
            journalDirectory, installationId, directoryPolicy);
        _ = counter.ReadAsync(CancellationToken.None).GetAwaiter().GetResult();
    }

    private static void WriteNew(
        string journalDirectory,
        O46SecurityProfileState state,
        SecurityIdentifier serviceSid,
        string fileName = FileName)
    {
        state.Validate(state.InstallationId);
        var path = Path.Combine(Path.GetFullPath(journalDirectory), fileName);
        if (File.Exists(path))
            throw new IOException("An O-46 security profile already exists; it cannot be overwritten.");

        var plaintext = JsonSerializer.SerializeToUtf8Bytes(state, JsonOptions);
        var entropy = CreateEntropy(state.InstallationId);
        byte[]? protectedPayload = null;
        byte[]? encoded = null;
        try
        {
            protectedPayload = ProtectedData.Protect(
                plaintext, entropy, DataProtectionScope.LocalMachine);
            if (protectedPayload.Length is <= 0 or > MaximumProtectedBytes)
                throw new CryptographicException("DPAPI returned an invalid O-46 security profile envelope.");

            encoded = new byte[checked(HeaderLength + protectedPayload.Length)];
            Magic.CopyTo(encoded, 0);
            encoded[8] = FormatVersion;
            state.InstallationId.TryWriteBytes(encoded.AsSpan(9, 16));
            BinaryPrimitives.WriteInt32LittleEndian(
                encoded.AsSpan(25, sizeof(int)), protectedPayload.Length);
            protectedPayload.CopyTo(encoded, HeaderLength);

            using (var stream = new FileStream(
                       path, FileMode.CreateNew, FileAccess.Write, FileShare.None,
                       4096, FileOptions.WriteThrough))
            {
                stream.Write(encoded);
                stream.Flush(flushToDisk: true);
            }

            ValidateProfileFileAcl(path, serviceSid);
        }
        catch
        {
            // A partial CreateNew profile remains as evidence. Setup may only
            // recover a fully readable exact profile; it never replaces it.
            throw;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(plaintext);
            CryptographicOperations.ZeroMemory(entropy);
            if (protectedPayload is not null) CryptographicOperations.ZeroMemory(protectedPayload);
            if (encoded is not null) CryptographicOperations.ZeroMemory(encoded);
        }
    }

    private static void EnsureExactProfile(
        O46SecurityProfileState expected,
        O46SecurityProfileState actual)
    {
        if (expected.SchemaVersion != actual.SchemaVersion ||
            expected.InstallationId != actual.InstallationId ||
            expected.Kind != actual.Kind ||
            !string.Equals(expected.ProviderName, actual.ProviderName, StringComparison.Ordinal) ||
            expected.CounterAssurance != actual.CounterAssurance ||
            expected.HardwareBacked != actual.HardwareBacked ||
            expected.HardwareAntiRollback != actual.HardwareAntiRollback ||
            expected.TpmNvIndex != actual.TpmNvIndex ||
            !string.Equals(expected.TpmNvExpectedNameHex, actual.TpmNvExpectedNameHex, StringComparison.Ordinal) ||
            expected.TpmNvExpectedAttributes != actual.TpmNvExpectedAttributes)
        {
            throw new InvalidDataException("The persisted O-46 security profile differs from the exact selected profile.");
        }
    }

    private static byte[] CreateEntropy(Guid installationId)
    {
        var label = "MDGsm/O46/SecurityProfile/v1/"u8;
        var material = new byte[label.Length + 16];
        label.CopyTo(material);
        installationId.TryWriteBytes(material.AsSpan(label.Length, 16));
        try { return SHA256.HashData(material); }
        finally { CryptographicOperations.ZeroMemory(material); }
    }

    private static void ValidateProfileFileAcl(string path, SecurityIdentifier serviceSid)
    {
        var security = new FileInfo(path).GetAccessControl(
            AccessControlSections.Access | AccessControlSections.Owner);
        if (security.AreAccessRulesProtected)
            throw new UnauthorizedAccessException("The O-46 security profile file DACL must inherit from the protected Journal directory.");

        var owner = security.GetOwner(typeof(SecurityIdentifier)) as SecurityIdentifier
            ?? throw new UnauthorizedAccessException("The O-46 security profile owner SID could not be established.");
        if (!owner.Equals(SystemSid) && !owner.Equals(serviceSid))
            throw new UnauthorizedAccessException("The O-46 security profile file owner is outside the SYSTEM/Service boundary.");

        var entries = security.GetAccessRules(true, true, typeof(SecurityIdentifier))
            .Cast<FileSystemAccessRule>()
            .ToArray();
        if (entries.Length != 2)
            throw new UnauthorizedAccessException("The O-46 security profile file must inherit exactly two SYSTEM/Service ACEs.");

        var systemCount = 0;
        var serviceCount = 0;
        foreach (var rule in entries)
        {
            if (!rule.IsInherited ||
                rule.AccessControlType != AccessControlType.Allow ||
                rule.FileSystemRights != FileSystemRights.FullControl ||
                rule.PropagationFlags != PropagationFlags.None ||
                rule.InheritanceFlags != InheritanceFlags.None ||
                rule.IdentityReference is not SecurityIdentifier sid)
            {
                throw new UnauthorizedAccessException("The O-46 security profile file contains an unexpected ACE.");
            }

            if (sid.Equals(SystemSid)) systemCount++;
            else if (sid.Equals(serviceSid)) serviceCount++;
            else throw new UnauthorizedAccessException("The O-46 security profile file grants access to an unexpected SID.");
        }

        if (systemCount != 1 || serviceCount != 1)
            throw new UnauthorizedAccessException("The O-46 security profile file must inherit one SYSTEM and one Service SID ACE.");
    }

    private static void EnsureRegularFile(string path)
    {
        if (!File.Exists(path))
            throw new FileNotFoundException("The O-46 security profile file is missing.", path);
        if ((File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0)
            throw new UnauthorizedAccessException("The O-46 security profile file must not be a reparse point.");
    }

    private static void EnsureLocalSystem()
    {
        using var identity = WindowsIdentity.GetCurrent(TokenAccessLevels.Query);
        if (!identity.IsSystem)
            throw new UnauthorizedAccessException("O-46 security profile provisioning requires the LocalSystem Setup context.");
    }

    private static void EnsureWindows()
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("O-46 security profiles require Windows DPAPI and NTFS.");
    }
}
