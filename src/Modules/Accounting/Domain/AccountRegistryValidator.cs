namespace MDGsm.Accounting.Domain;

public enum AccountRegistryIssueCode
{
    MissingAccountId,
    DuplicateAccountId,
    InvalidAccountCode,
    DuplicateAccountCode,
    ProhibitedAccountCode,
    UnapprovedCandidateAccountCode,
    IncompleteCanonicalAttributes,
    MissingParentAccount,
    ParentCycle,
    ParentLevelOrderMismatch,
    ExplicitParentRelationMismatch,
    UnsupportedAccountGroup,
    AccountLevelCodeMismatch,
    ParentAccountGroupMismatch,
    ParentMustBeNonPostable
}

public sealed record AccountRegistryIssue(
    AccountRegistryIssueCode Code,
    string AccountCode,
    string Description);

/// <summary>
/// Validates one proposed canonical COA snapshot. This is not a substitute for
/// database-wide uniqueness constraints or historical code-reuse checks.
/// Parent links are accepted only from explicit ParentAccountId evidence; the
/// validator never infers hierarchy from AccountCode prefixes.
/// </summary>
public static class AccountRegistryValidator
{
    private static readonly (string ChildCode, string ParentCode)[] ExplicitParentRelations =
    [
        ("110302", "1103"),
        ("110401", "1104"), ("110402", "1104"), ("110403", "1104"), ("110404", "1104"),
        ("110601", "1106"), ("110602", "1106"),
        ("110701", "1107"), ("110702", "1107"), ("110703", "1107"),
        ("110801", "1108"), ("110802", "1108"), ("110803", "1108"), ("110804", "1108"),
        ("110805", "1108"), ("110806", "1108"), ("110807", "1108"), ("110808", "1108"),
        ("610801", "6108"),
        ("620201", "6202")
    ];

    public static IReadOnlyList<AccountRegistryIssue> Validate(IEnumerable<AccountDefinition> accounts)
    {
        ArgumentNullException.ThrowIfNull(accounts);
        var items = accounts.ToArray();
        var issues = new List<AccountRegistryIssue>();

        foreach (var account in items)
        {
            if (account.AccountId is null || account.AccountId == Guid.Empty)
                issues.Add(new(AccountRegistryIssueCode.MissingAccountId, account.AccountCode, "Canonical AccountId is missing or empty."));

            if (string.IsNullOrWhiteSpace(account.AccountCode) ||
                account.AccountCode.Any(character => !char.IsAsciiDigit(character)) ||
                account.AccountCode.Length is not (4 or 6))
                issues.Add(new(AccountRegistryIssueCode.InvalidAccountCode, account.AccountCode, "AccountCode must contain exactly four or six ASCII digits."));

            if (!string.IsNullOrWhiteSpace(account.AccountCode) && account.AccountCode.Length is 4 or 6)
            {
                if (account.AccountCode[0] is < '1' or > '6')
                    issues.Add(new(AccountRegistryIssueCode.UnsupportedAccountGroup, account.AccountCode, "Only source-defined COA groups 1 through 6 are supported."));

                var expectedLevel = account.AccountCode.Length == 4 ? 2 : 3;
                if (account.CanonicalAttributes?.Level != expectedLevel)
                    issues.Add(new(AccountRegistryIssueCode.AccountLevelCodeMismatch, account.AccountCode, $"A {account.AccountCode.Length}-digit account must be at level {expectedLevel}."));

                if (expectedLevel == 2 && account.CanonicalAttributes?.ParentAccountId is not null)
                    issues.Add(new(AccountRegistryIssueCode.ParentLevelOrderMismatch, account.AccountCode, "A four-digit total belongs directly under its one-digit group, not another account."));

                if (expectedLevel == 3 && account.CanonicalAttributes?.ParentAccountId is null)
                    issues.Add(new(AccountRegistryIssueCode.MissingParentAccount, account.AccountCode, "A six-digit subsidiary requires an explicitly evidenced four-digit parent."));
            }

            if (account.IsProhibited)
                issues.Add(new(AccountRegistryIssueCode.ProhibitedAccountCode, account.AccountCode, "110809 is prohibited and cannot be registered or used."));

            if (CoaStage1ConflictResolutionCatalog.IsUnapprovedAccountCreationCandidate(account.AccountCode))
                issues.Add(new(
                    AccountRegistryIssueCode.UnapprovedCandidateAccountCode,
                    account.AccountCode,
                    "This candidate AccountCode is not authorized for creation until its independent role, Canonical evidence and owner decision are complete."));

            if (account.CanonicalAttributes is null || !account.CanonicalAttributes.IsCompleteFor(account))
                issues.Add(new(AccountRegistryIssueCode.IncompleteCanonicalAttributes, account.AccountCode, "Canonical field-level evidence is missing, incomplete or inconsistent."));
        }

        foreach (var group in items
                     .Where(item => item.AccountId.HasValue && item.AccountId != Guid.Empty)
                     .GroupBy(item => item.AccountId!.Value)
                     .Where(group => group.Count() > 1))
        {
            foreach (var account in group)
                issues.Add(new(AccountRegistryIssueCode.DuplicateAccountId, account.AccountCode, "AccountId must be unique within the canonical registry snapshot."));
        }

        foreach (var group in items
                     .Where(item => !string.IsNullOrWhiteSpace(item.AccountCode))
                     .GroupBy(item => item.AccountCode, StringComparer.Ordinal)
                     .Where(group => group.Count() > 1))
        {
            foreach (var account in group)
                issues.Add(new(AccountRegistryIssueCode.DuplicateAccountCode, account.AccountCode, "AccountCode must be unique within the canonical registry snapshot."));
        }

        var uniqueById = items
            .Where(item => item.AccountId.HasValue && item.AccountId != Guid.Empty)
            .GroupBy(item => item.AccountId!.Value)
            .Where(group => group.Count() == 1)
            .ToDictionary(group => group.Key, group => group.Single());

        foreach (var account in items)
        {
            var parentId = account.CanonicalAttributes?.ParentAccountId;
            if (!parentId.HasValue)
                continue;

            if (!uniqueById.TryGetValue(parentId.Value, out var parent))
            {
                issues.Add(new(AccountRegistryIssueCode.MissingParentAccount, account.AccountCode, "ParentAccountId must resolve to exactly one canonical account."));
                continue;
            }

            var parentLevel = parent.CanonicalAttributes?.Level;
            var childLevel = account.CanonicalAttributes?.Level;
            if (parentLevel.HasValue && childLevel.HasValue && parentLevel.Value != childLevel.Value - 1)
                issues.Add(new(AccountRegistryIssueCode.ParentLevelOrderMismatch, account.AccountCode, "A child account must be exactly one level below its explicitly referenced parent."));

            if (!string.IsNullOrWhiteSpace(parent.AccountCode) &&
                !string.IsNullOrWhiteSpace(account.AccountCode) &&
                parent.AccountCode[0] != account.AccountCode[0])
                issues.Add(new(AccountRegistryIssueCode.ParentAccountGroupMismatch, account.AccountCode, "A child and its explicit parent must belong to the same one-digit accounting group."));
        }

        var parentById = uniqueById.Values
            .Where(account => account.CanonicalAttributes?.ParentAccountId is not null)
            .ToDictionary(account => account.AccountId!.Value, account => account.CanonicalAttributes!.ParentAccountId!.Value);

        foreach (var parentId in parentById.Values.Distinct())
        {
            if (uniqueById.TryGetValue(parentId, out var parent) &&
                (parent.Postable is not false || parent.DirectPostingAllowed is not false))
            {
                issues.Add(new(
                    AccountRegistryIssueCode.ParentMustBeNonPostable,
                    parent.AccountCode,
                    "An account with one or more children must explicitly set Postable=false and DirectPostingAllowed=false."));
            }
        }

        foreach (var startId in parentById.Keys)
        {
            var visited = new HashSet<Guid>();
            var current = startId;
            while (parentById.TryGetValue(current, out var parentId))
            {
                if (!visited.Add(current))
                {
                    var accountCode = uniqueById.TryGetValue(current, out var cycleAccount)
                        ? cycleAccount.AccountCode
                        : current.ToString("D");
                    issues.Add(new(AccountRegistryIssueCode.ParentCycle, accountCode, "ParentAccountId relationships must be acyclic."));
                    break;
                }

                current = parentId;
            }
        }

        var uniqueByCode = items
            .Where(item => !string.IsNullOrWhiteSpace(item.AccountCode))
            .GroupBy(item => item.AccountCode, StringComparer.Ordinal)
            .Where(group => group.Count() == 1)
            .ToDictionary(group => group.Key, group => group.Single(), StringComparer.Ordinal);

        foreach (var (childCode, parentCode) in ExplicitParentRelations)
        {
            if (!uniqueByCode.TryGetValue(childCode, out var child))
                continue;

            if (!uniqueByCode.TryGetValue(parentCode, out var parent) ||
                parent.AccountId is null ||
                child.CanonicalAttributes?.ParentAccountId != parent.AccountId)
            {
                issues.Add(new(
                    AccountRegistryIssueCode.ExplicitParentRelationMismatch,
                    childCode,
                    $"The explicit source-declared parent relation {parentCode} -> {childCode} is not represented by ParentAccountId."));
            }
        }

        return issues
            .Distinct()
            .OrderBy(issue => issue.Code)
            .ThenBy(issue => issue.AccountCode, StringComparer.Ordinal)
            .ToArray();
    }
}
