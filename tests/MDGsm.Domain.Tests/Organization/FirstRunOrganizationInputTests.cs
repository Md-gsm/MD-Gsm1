using System;
using MDGsm.Organization.Application;
using Xunit;

namespace MDGsm.Domain.Tests.Organization;

public sealed class FirstRunOrganizationInputTests
{
    [Fact]
    public void Requires_and_trims_the_shop_display_name()
    {
        var input = FirstRunOrganizationInput.Create("  فروشگاه موبایل مرکزی  ");

        Assert.Equal("فروشگاه موبایل مرکزی", input.ShopDisplayName);
    }

    [Fact]
    public void Preserves_internal_spacing_and_user_supplied_text()
    {
        var input = FirstRunOrganizationInput.Create("  تعمیرات و فروش  موبایل  ");

        Assert.Equal("تعمیرات و فروش  موبایل", input.ShopDisplayName);
    }

    [Fact]
    public void Rejects_null_empty_and_whitespace_only_names()
    {
        Assert.Throws<ArgumentNullException>(
            () => FirstRunOrganizationInput.Create(null!));
        Assert.Throws<ArgumentException>(
            () => FirstRunOrganizationInput.Create(string.Empty));
        Assert.Throws<ArgumentException>(
            () => FirstRunOrganizationInput.Create("   "));
    }
}
