using System;
using MDGsm.IdentityAccess.Domain;
using MDGsm.Organization.Application;
using MDGsm.Organization.Domain;
using Xunit;

namespace MDGsm.Domain.Tests.Organization;

public sealed class OrganizationPolicyNormalizationTests
{
    [Fact]
    public void Business_code_uses_NFC_and_trims_only_outer_whitespace()
    {
        var composed=BusinessCode.Create("  café  ");
        var decomposed=BusinessCode.Create("  cafe\u0301  ");

        Assert.Equal("café",composed.Value);
        Assert.Equal(composed,decomposed);
        Assert.True(BusinessCodeUtf8Comparer.Instance.Equals(composed,decomposed));
    }

    [Fact]
    public void Business_code_preserves_case_punctuation_and_non_Ascii_digits()
    {
        var upper=BusinessCode.Create(" B-۱۲۳ ");
        var lower=BusinessCode.Create("b-۱۲۳");

        Assert.Equal("B-۱۲۳",upper.Value);
        Assert.Equal("b-۱۲۳",lower.Value);
        Assert.NotEqual(upper,lower);
        Assert.NotEqual(0,BusinessCodeUtf8Comparer.Instance.Compare(upper,lower));
    }

    [Theory]
    [InlineData("A B")]
    [InlineData("A\tB")]
    [InlineData("A\nB")]
    [InlineData("\tABC")]
    [InlineData("ABC\n")]
    [InlineData("A\u200BB")]
    [InlineData("A\u202EB")]
    [InlineData("\u0000")]
    [InlineData("   ")]
    public void Business_code_rejects_embedded_whitespace_control_and_format_characters(string value)
    {
        Assert.Throws<ArgumentException>(()=>BusinessCode.Create(value));
    }

    [Fact]
    public void Permission_code_requires_exact_canonical_ascii_syntax_without_rewriting()
    {
        var key=OrganizationPermissionCode.Create("reports.read");
        Assert.Equal("reports.read",key.Value);
        Assert.Throws<ArgumentException>(()=>OrganizationPermissionCode.Create("Reports.read"));
        Assert.Throws<ArgumentException>(()=>OrganizationPermissionCode.Create(" reports.read"));
        Assert.Throws<ArgumentException>(()=>OrganizationPermissionCode.Create("reports.read "));
        Assert.Throws<ArgumentException>(()=>OrganizationPermissionCode.Create("reports..read"));
        Assert.Throws<ArgumentException>(()=>OrganizationPermissionCode.Create("reports.*"));
    }

    [Fact]
    public void Permission_code_syntax_does_not_register_or_grant_an_unapproved_key()
    {
        var candidate=OrganizationPermissionCode.Create("organization.branches.read");

        Assert.Equal("organization.branches.read",candidate.Value);
        Assert.False(PermissionCatalog.IsKnown(candidate.Value));
        Assert.True(PermissionCatalog.IsKnown("reports.read"));
    }
}