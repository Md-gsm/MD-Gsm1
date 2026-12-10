using System.Net.Mail;

namespace MDGsm.IdentityAccess.Domain;

/// <summary>
/// Accepts exactly one syntactically valid mailbox address. Display-name
/// forms, multiple recipients, header folding and surrounding whitespace are
/// rejected so the address remains an unambiguous recovery destination.
/// </summary>
public static class EmailAddressPolicy
{
    public const int MaximumLength = 320;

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
