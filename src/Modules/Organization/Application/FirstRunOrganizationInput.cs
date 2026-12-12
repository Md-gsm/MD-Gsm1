using System;

namespace MDGsm.Organization.Application;

/// <summary>
/// The Organization-owned shop name collected on the first-run business page.
/// Accounting period fields are deliberately not included in this input.
/// </summary>
public sealed record FirstRunOrganizationInput
{
    private FirstRunOrganizationInput(string shopDisplayName)
    {
        ShopDisplayName = shopDisplayName;
    }

    /// <summary>
    /// Display/business name persisted by Organization on the initial shop
    /// OrganizationUnit. It is not a legal-entity name or an Accounting field.
    /// </summary>
    public string ShopDisplayName { get; }

    public static FirstRunOrganizationInput Create(string shopDisplayName)
    {
        ArgumentNullException.ThrowIfNull(shopDisplayName);

        var normalized = shopDisplayName.Trim();
        if (normalized.Length == 0)
        {
            throw new ArgumentException(
                "A non-empty shop display name is required.",
                nameof(shopDisplayName));
        }

        return new FirstRunOrganizationInput(normalized);
    }
}
