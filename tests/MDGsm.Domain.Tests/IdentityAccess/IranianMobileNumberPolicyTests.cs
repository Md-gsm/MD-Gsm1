using MDGsm.IdentityAccess.Domain;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

public sealed class IranianMobileNumberPolicyTests
{
    [Theory]
    [InlineData("09120000000", "+989120000000")]
    [InlineData("+989120000000", "+989120000000")]
    [InlineData("989120000000", "+989120000000")]
    [InlineData("00989120000000", "+989120000000")]
    [InlineData("0912 000 0000", "+989120000000")]
    [InlineData("0912-000-0000", "+989120000000")]
    [InlineData("(0912) 000-0000", "+989120000000")]
    [InlineData("۰۹۱۲۰۰۰۰۰۰۰", "+989120000000")]
    [InlineData("٠٩١٢٠٠٠٠٠٠٠", "+989120000000")]
    public void TryNormalize_accepts_valid_Iranian_mobile_forms_and_returns_canonical_E164(
        string input,
        string expected)
    {
        Assert.True(IranianMobileNumberPolicy.TryNormalize(input, out var actual));
        Assert.Equal(expected, actual);
        Assert.True(IranianMobileNumberPolicy.IsCanonicalE164(actual));
    }

    [Theory]
    [InlineData(null)]
    [InlineData("")]
    [InlineData("   ")]
    [InlineData("0912000000")]
    [InlineData("091200000000")]
    [InlineData("+441234567890")]
    [InlineData("00971234567890")]
    [InlineData("98912000000")]
    [InlineData("+98912000000")]
    [InlineData("0912000000A")]
    [InlineData("++989120000000")]
    [InlineData("09+120000000")]
    [InlineData("0912/000/0000")]
    [InlineData("0912,000,0000")]
    [InlineData("091200000000000000000000000000000000000000")]
    public void TryNormalize_rejects_malformed_or_non_Iranian_mobile_values(string? input)
    {
        Assert.False(IranianMobileNumberPolicy.TryNormalize(input, out var normalized));
        Assert.Equal(string.Empty, normalized);
    }

    [Theory]
    [InlineData("+989120000000", true)]
    [InlineData("09120000000", false)]
    [InlineData("989120000000", false)]
    [InlineData("+441234567890", false)]
    [InlineData(null, false)]
    public void IsCanonicalE164_accepts_only_canonical_Iranian_mobile_values(string? value, bool expected)
    {
        Assert.Equal(expected, IranianMobileNumberPolicy.IsCanonicalE164(value));
    }
}
