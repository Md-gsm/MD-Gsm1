using System.Net.Mail;

namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

/// <summary>
/// Read-only compatibility validator for the email field in already-protected
/// O-46 v1 setup Journals. It is not a recovery destination policy, is never
/// called by an HTTP or password-recovery path, and is not used for new v2 claims.
/// </summary>
internal static class LegacyO46EmailJournalCompatibilityPolicy
{
    private const int MaximumLength = 320;

    public static bool IsSingleMailboxAddress(string? value)
    {
        if (string.IsNullOrWhiteSpace(value) || value.Length > MaximumLength ||
            value.Contains('\r') || value.Contains('\n'))
            return false;

        try
        {
            var parsed = new MailAddress(value);
            return string.Equals(parsed.Address, value, StringComparison.OrdinalIgnoreCase);
        }
        catch (FormatException)
        {
            return false;
        }
    }
}
