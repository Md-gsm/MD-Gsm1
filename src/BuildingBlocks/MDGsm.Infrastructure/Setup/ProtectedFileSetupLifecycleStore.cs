using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using System.Text.Json;
using MDGsm.Application.SetupLifecycle;

namespace MDGsm.Infrastructure.Setup;

/// <summary>
/// Persists the installer-owned Central Setup lifecycle file. The API can
/// update it only when its dedicated Windows Service SID is present in the
/// current token and the directory/file DACLs match the installer contract.
/// </summary>
public sealed class ProtectedFileSetupLifecycleStore : ICentralSetupLifecycleStore
{
    private readonly string _stateFilePath;
    private readonly string _databaseStatePath;
    private readonly string _serviceName;
    private readonly SemaphoreSlim _gate = new(1, 1);
    private readonly JsonSerializerOptions _jsonOptions = new()
    {
        PropertyNameCaseInsensitive = true,
        WriteIndented = true
    };

    public ProtectedFileSetupLifecycleStore(
        string stateFilePath,
        string databaseStatePath,
        string serviceName)
    {
        _stateFilePath = Path.GetFullPath(stateFilePath);
        _databaseStatePath = Path.GetFullPath(databaseStatePath);
        _serviceName = string.IsNullOrWhiteSpace(serviceName)
            ? throw new ArgumentException("A Windows service name is required.", nameof(serviceName))
            : serviceName;
    }

    public async Task<SetupLifecycleReadResult> ReadAsync(CancellationToken cancellationToken)
    {
        await _gate.WaitAsync(cancellationToken);
        try
        {
            EnsureTrustedServiceIdentity();
            VerifyProtectedAcl(out var installationId);
            var bytes = await File.ReadAllBytesAsync(_stateFilePath, cancellationToken);
            var snapshot = System.Text.Json.JsonSerializer.Deserialize<SetupLifecycleSnapshot>(bytes, _jsonOptions)
                ?? throw new InvalidDataException("The Central Setup lifecycle file is empty or invalid.");
            if (snapshot.InstallationId != installationId)
                throw new InvalidDataException("The Setup lifecycle InstallationId does not match the installer-owned database state.");
            return new SetupLifecycleReadResult(Convert.ToHexString(SHA256.HashData(bytes)), snapshot);
        }
        finally
        {
            _gate.Release();
        }
    }

    public async Task<bool> TryWriteAsync(
        string expectedRevision,
        SetupLifecycleSnapshot next,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(next);
        await _gate.WaitAsync(cancellationToken);
        string? temporaryPath = null;
        string? backupPath = null;
        try
        {
            EnsureTrustedServiceIdentity();
            VerifyProtectedAcl(out var installationId);
            var currentBytes = await File.ReadAllBytesAsync(_stateFilePath, cancellationToken);
            var revision = Convert.ToHexString(SHA256.HashData(currentBytes));
            if (!CryptographicOperations.FixedTimeEquals(
                    Encoding.ASCII.GetBytes(revision),
                    Encoding.ASCII.GetBytes(expectedRevision)))
                return false;

            var current = System.Text.Json.JsonSerializer.Deserialize<SetupLifecycleSnapshot>(currentBytes, _jsonOptions)
                ?? throw new InvalidDataException("The current Central Setup lifecycle file is invalid.");
            if (next.InstallationId != installationId ||
                !IsAllowedAppendOnlyTransition(current, next))
                throw new InvalidOperationException("The requested Setup lifecycle write is not a valid append-only transition.");

            var payload = System.Text.Json.JsonSerializer.SerializeToUtf8Bytes(next, _jsonOptions);
            temporaryPath = _stateFilePath + "." + Guid.NewGuid().ToString("N") + ".tmp";
            backupPath = _stateFilePath + "." + Guid.NewGuid().ToString("N") + ".bak";
            await using (var stream = new FileStream(
                temporaryPath,
                FileMode.CreateNew,
                FileAccess.Write,
                FileShare.None,
                4096,
                FileOptions.WriteThrough | FileOptions.Asynchronous))
            {
                await stream.WriteAsync(payload, cancellationToken);
                await stream.FlushAsync(cancellationToken);
                stream.Flush(flushToDisk: true);
            }

            CopyProtectedFileAcl(_stateFilePath, temporaryPath);
            File.Replace(temporaryPath, _stateFilePath, backupPath, ignoreMetadataErrors: true);
            temporaryPath = null;
            if (File.Exists(backupPath))
                File.Delete(backupPath);
            backupPath = null;

            VerifyProtectedAcl(out _);
            var savedBytes = await File.ReadAllBytesAsync(_stateFilePath, cancellationToken);
            var saved = System.Text.Json.JsonSerializer.Deserialize<SetupLifecycleSnapshot>(savedBytes, _jsonOptions);
            return saved == next;
        }
        finally
        {
            if (temporaryPath is not null && File.Exists(temporaryPath))
                File.Delete(temporaryPath);
            if (backupPath is not null && File.Exists(backupPath))
                File.Delete(backupPath);
            _gate.Release();
        }
    }

    private void EnsureTrustedServiceIdentity()
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("Protected Setup lifecycle writes are Windows-service-only.");

        var serviceSid = new NTAccount("NT SERVICE", _serviceName)
            .Translate(typeof(SecurityIdentifier)) as SecurityIdentifier
            ?? throw new UnauthorizedAccessException("The MDGsmApi Service SID cannot be resolved.");
        using var identity = WindowsIdentity.GetCurrent(TokenAccessLevels.Query);
        if (identity.Groups?.OfType<SecurityIdentifier>().Any(group => group.Value == serviceSid.Value) != true)
            throw new UnauthorizedAccessException("The current process token does not contain its dedicated MDGsmApi Service SID.");
    }

    private void VerifyProtectedAcl(out Guid installationId)
    {
        using var database = JsonDocument.Parse(File.ReadAllText(_databaseStatePath, Encoding.UTF8));
        var databaseRoot = database.RootElement;
        installationId = Guid.Parse(databaseRoot.GetProperty("InstallationId").GetString() ?? string.Empty);
        var adminSid = new SecurityIdentifier(databaseRoot.GetProperty("ProvisioningAdminSid").GetString() ?? string.Empty);
        var systemSid = new SecurityIdentifier("S-1-5-18");
        var serviceSid = new NTAccount("NT SERVICE", _serviceName)
            .Translate(typeof(SecurityIdentifier)) as SecurityIdentifier
            ?? throw new UnauthorizedAccessException("The MDGsmApi Service SID cannot be resolved.");
        var directoryPath = Path.GetDirectoryName(_stateFilePath)
            ?? throw new InvalidOperationException("The Setup lifecycle state directory is invalid.");

        VerifyAclTarget(Directory.GetAccessControl(directoryPath), isDirectory: true, adminSid, systemSid, serviceSid);
        VerifyAclTarget(File.GetAccessControl(_stateFilePath), isDirectory: false, adminSid, systemSid, serviceSid);
    }

    private static void VerifyAclTarget(
        FileSystemSecurity acl,
        bool isDirectory,
        SecurityIdentifier adminSid,
        SecurityIdentifier systemSid,
        SecurityIdentifier serviceSid)
    {
        if (!acl.AreAccessRulesProtected)
            throw new UnauthorizedAccessException("The Central Setup lifecycle ACL is not protected from inheritance.");

        var owner = acl.GetOwner(typeof(SecurityIdentifier)) as SecurityIdentifier;
        if (owner?.Value != adminSid.Value)
            throw new UnauthorizedAccessException("The Central Setup lifecycle ACL owner does not match the recorded provisioning administrator.");

        var rules = acl.GetAccessRules(true, false, typeof(SecurityIdentifier))
            .Cast<FileSystemAccessRule>()
            .ToArray();
        if (rules.Length != 3)
            throw new UnauthorizedAccessException("The Central Setup lifecycle ACL has an unexpected number of entries.");

        var seen = new HashSet<string>(StringComparer.Ordinal);
        var directoryInheritance = InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit;
        foreach (var rule in rules)
        {
            var sid = ((SecurityIdentifier)rule.IdentityReference).Value;
            if (!seen.Add(sid) || rule.AccessControlType != AccessControlType.Allow || rule.IsInherited)
                throw new UnauthorizedAccessException("The Central Setup lifecycle ACL contains a duplicate, inherited or denied entry.");

            if (sid == adminSid.Value || sid == systemSid.Value)
            {
                if ((rule.FileSystemRights & FileSystemRights.FullControl) != FileSystemRights.FullControl)
                    throw new UnauthorizedAccessException("The provisioning administrator and SYSTEM require FullControl.");
            }
            else if (sid == serviceSid.Value)
            {
                if ((rule.FileSystemRights & FileSystemRights.Modify) != FileSystemRights.Modify)
                    throw new UnauthorizedAccessException("The MDGsmApi Service SID requires Modify on the Setup lifecycle state.");
            }
            else
            {
                throw new UnauthorizedAccessException("The Central Setup lifecycle ACL contains an unapproved SID.");
            }

            var expectedInheritance = isDirectory ? directoryInheritance : InheritanceFlags.None;
            if (rule.InheritanceFlags != expectedInheritance || rule.PropagationFlags != PropagationFlags.None)
                throw new UnauthorizedAccessException("The Central Setup lifecycle ACL inheritance flags do not match the installer contract.");
        }

        if (!seen.SetEquals([adminSid.Value, systemSid.Value, serviceSid.Value]))
            throw new UnauthorizedAccessException("The Central Setup lifecycle ACL is missing a required principal.");
    }

    private static void CopyProtectedFileAcl(string sourcePath, string destinationPath)
    {
        var source = File.GetAccessControl(sourcePath, AccessControlSections.Access | AccessControlSections.Owner);
        var owner = source.GetOwner(typeof(SecurityIdentifier)) as SecurityIdentifier
            ?? throw new UnauthorizedAccessException("The Setup state file has no valid owner SID.");
        var destination = new FileSecurity();
        destination.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
        destination.SetOwner(owner);
        foreach (FileSystemAccessRule rule in source.GetAccessRules(true, false, typeof(SecurityIdentifier)))
            destination.AddAccessRule(rule);
        File.SetAccessControl(destinationPath, destination);
    }

    private static bool IsAllowedAppendOnlyTransition(
        SetupLifecycleSnapshot current,
        SetupLifecycleSnapshot next)
    {
        if (current.SchemaVersion != 1 || next.SchemaVersion != 1 ||
            current.InstallationId != next.InstallationId ||
            current.SetupOperationId is null || current.SetupOperationId != next.SetupOperationId ||
            current.Status is SetupLifecycleStatus.RecoveryRequired or SetupLifecycleStatus.Completed ||
            !SetupLifecycleStatus.IsKnown(next.Status) ||
            next.Status == SetupLifecycleStatus.RecoveryRequired ||
            next.CreatedAtUtc != current.CreatedAtUtc ||
            next.UpdatedAtUtc <= current.UpdatedAtUtc)
            return false;

        foreach (var pair in current.Receipts)
            if (!next.Receipts.TryGetValue(pair.Key, out var receipt) || receipt != pair.Value)
                return false;

        var expectedCount = next.Status == SetupLifecycleStatus.Completed
            ? current.Receipts.Count
            : current.Receipts.Count + 1;
        if (next.Receipts.Count != expectedCount)
            return false;

        var allowed = (current.Status, next.Status) switch
        {
            (SetupLifecycleStatus.NotStarted, SetupLifecycleStatus.OwnerBound) => true,
            (SetupLifecycleStatus.OwnerBound, SetupLifecycleStatus.OrganizationCreated) => true,
            (SetupLifecycleStatus.OrganizationCreated, SetupLifecycleStatus.InitialFiscalPeriodCreated) => true,
            (SetupLifecycleStatus.InitialFiscalPeriodCreated, SetupLifecycleStatus.Completed) => true,
            _ => false
        };
        return allowed && (next.Status == SetupLifecycleStatus.Completed) == (next.CompletedAtUtc is not null);
    }
}
