using System.Text;
using System.Text.RegularExpressions;

namespace MDGsm.IdentityAccess.Domain;

/// <summary>
/// Canonicalizes Iranian mobile numbers for the Owner contact field.
/// Accepted input may be national (09xxxxxxxxx), international (+989xxxxxxxxx
/// or 00989xxxxxxxxx), and may contain harmless visual separators. The persisted
/// value is always E.164 (+989xxxxxxxxx).
/// </summary>
public static class IranianMobileNumberPolicy
{
    public const int MaximumInputLength = 32;
    public const int MaximumE164Length = 13;
    private static readonly Regex CanonicalPattern = new(
        @"^\+989[0-9]{9}$",
        RegexOptions.CultureInvariant | RegexOptions.Compiled);

    public static bool TryNormalize(string? value, out string phoneE164)
    {
        phoneE164 = string.Empty;
        if (string.IsNullOrWhiteSpace(value) || value.Length > MaximumInputLength)
            return false;

        var builder = new StringBuilder(value.Length + 3);
        foreach (var character in value.Trim())
        {
            if (char.IsWhiteSpace(character) || character is '-' or '(' or ')')
                continue;

            if (character is >= '0' and <= '9')
            {
                builder.Append(character);
                continue;
            }

            if (character is >= '۰' and <= '۹')
            {
                builder.Append((char)('0' + character - '۰'));
                continue;
            }

            if (character is >= '٠' and <= '٩')
            {
                builder.Append((char)('0' + character - '٠'));
                continue;
            }

            if (character == '+' && builder.Length == 0)
            {
                builder.Append(character);
                continue;
            }

            return false;
        }

        var compact = builder.ToString();
        if (compact.StartsWith("0098", StringComparison.Ordinal))
            compact = "+" + compact[2..];
        else if (compact.StartsWith("98", StringComparison.Ordinal))
            compact = "+" + compact;
        else if (compact.StartsWith('0'))
            compact = "+98" + compact[1..];

        if (compact.Length > MaximumE164Length || !CanonicalPattern.IsMatch(compact))
            return false;

        phoneE164 = compact;
        return true;
    }

    public static bool IsCanonicalE164(string? value) =>
        value is { Length: MaximumE164Length } && CanonicalPattern.IsMatch(value);
}
