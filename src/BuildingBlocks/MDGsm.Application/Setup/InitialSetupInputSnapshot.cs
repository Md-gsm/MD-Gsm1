using System;
using System.Globalization;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace MDGsm.Application.Setup;

/// <summary>
/// Non-secret, installer-owned input snapshot captured before the first Owner
/// claim. It is durable hand-off data only; Organization and Accounting remain
/// the sole owners of the committed Shop and FiscalPeriod business records.
/// </summary>
public sealed record InitialSetupInputSnapshot
{
    private InitialSetupInputSnapshot(
        Guid installationId,
        Guid setupOperationId,
        string shopDisplayName,
        int jalaliFiscalYear,
        string payloadFingerprint,
        DateTimeOffset capturedAtUtc)
    {
        InstallationId = installationId;
        SetupOperationId = setupOperationId;
        ShopDisplayName = shopDisplayName;
        JalaliFiscalYear = jalaliFiscalYear;
        PayloadFingerprint = payloadFingerprint;
        CapturedAtUtc = capturedAtUtc;
    }

    public Guid InstallationId { get; }
    public Guid SetupOperationId { get; }
    public string ShopDisplayName { get; }
    public int JalaliFiscalYear { get; }
    public string PayloadFingerprint { get; }
    public DateTimeOffset CapturedAtUtc { get; }

    public static InitialSetupInputSnapshot Create(
        Guid installationId,
        Guid setupOperationId,
        string shopDisplayName,
        int jalaliFiscalYear,
        DateTimeOffset capturedAtUtc)
    {
        if (installationId == Guid.Empty)
            throw new ArgumentException("InstallationId is required.", nameof(installationId));
        if (setupOperationId == Guid.Empty)
            throw new ArgumentException("SetupOperationId is required.", nameof(setupOperationId));
        ArgumentNullException.ThrowIfNull(shopDisplayName);
        var normalizedName = shopDisplayName.Trim();
        if (normalizedName.Length is 0 or > 200 ||
            normalizedName.Any(char.IsControl))
            throw new ArgumentException("Shop display name must be non-empty, control-free and at most 200 characters.", nameof(shopDisplayName));
        if (capturedAtUtc.Offset != TimeSpan.Zero)
            throw new ArgumentException("Input snapshot timestamp must be UTC.", nameof(capturedAtUtc));

        // Validate against the same BCL PersianCalendar range used by Accounting.
        _ = new PersianCalendar().GetDaysInMonth(jalaliFiscalYear, 12);
        var canonical = string.Join(
            "\n",
            "MDGSM.PLATFORM.FIRST_RUN_INPUTS",
            "v1",
            installationId.ToString("D"),
            setupOperationId.ToString("D"),
            normalizedName.Length.ToString(CultureInfo.InvariantCulture),
            normalizedName,
            jalaliFiscalYear.ToString(CultureInfo.InvariantCulture));
        var digest = SHA256.HashData(Encoding.UTF8.GetBytes(canonical));
        try
        {
            return new InitialSetupInputSnapshot(
                installationId,
                setupOperationId,
                normalizedName,
                jalaliFiscalYear,
                Convert.ToHexString(digest).ToLowerInvariant(),
                capturedAtUtc);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(digest);
        }
    }

    public bool Matches(InitialSetupInputSnapshot other) =>
        other is not null &&
        InstallationId == other.InstallationId &&
        SetupOperationId == other.SetupOperationId &&
        JalaliFiscalYear == other.JalaliFiscalYear &&
        StringComparer.Ordinal.Equals(ShopDisplayName, other.ShopDisplayName) &&
        StringComparer.Ordinal.Equals(PayloadFingerprint, other.PayloadFingerprint);
}

/// <summary>
/// Platform-owned staging port. Implementations persist only non-secret first-run
/// inputs and bind them to the installer-owned InstallationId/SetupOperationId.
/// </summary>
public interface IInitialSetupInputSnapshotStore
{
    ValueTask<InitialSetupInputSnapshot> SaveAsync(
        string shopDisplayName,
        int jalaliFiscalYear,
        CancellationToken cancellationToken);

    ValueTask<InitialSetupInputSnapshot?> ReadAsync(
        CancellationToken cancellationToken);
}
