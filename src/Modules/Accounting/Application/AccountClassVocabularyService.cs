using System.Data;
using System.Data.Common;
using System.Text.Json;
using System.Text.RegularExpressions;
using MDGsm.Accounting.Contracts;

namespace MDGsm.Accounting.Application;

public interface IAccountClassVocabularyQueryStore
{
    Task<IReadOnlyList<AccountClassVocabularyRow>> LoadApprovedAsync(
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken);
}

public sealed record AccountClassVocabularyRow(
    string Code,
    int DefinitionVersion,
    string LabelFa,
    string LabelEn,
    string SemanticDefinition,
    string StatementPlacement,
    string CompatibilityContractJson,
    string OwnerDecisionRef,
    int OwnerDecisionVersion,
    string ArchitectureDecisionRef,
    int ArchitectureDecisionVersion,
    string SourceRef,
    int SourceVersion,
    string SourceLocator);

public interface IAccountClassVocabularyService
{
    Task<AccountClassVocabularyCatalogResponse> GetApprovedCatalogAsync(
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken);

    Task<AccountClassVocabularyItemDto> RequireApprovedAsync(
        DbConnection connection,
        DbTransaction transaction,
        string code,
        CancellationToken cancellationToken);
}

public sealed class AccountClassNotApprovedException(string code)
    : InvalidOperationException($"AccountClass '{code}' is not present in the approved, current AccountClass vocabulary.")
{
    public string Code { get; } = code;
}

public sealed class AccountClassVocabularyService(IAccountClassVocabularyQueryStore store)
    : IAccountClassVocabularyService
{
    private static readonly Regex CodePattern = new(
        "\\A[A-Z][A-Z0-9_]{1,63}\\z",
        RegexOptions.CultureInvariant | RegexOptions.Compiled);

    public async Task<AccountClassVocabularyCatalogResponse> GetApprovedCatalogAsync(
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken)
    {
        ValidateSession(connection, transaction, cancellationToken);

        var rows = await store.LoadApprovedAsync(connection, transaction, cancellationToken)
            .ConfigureAwait(false);
        ArgumentNullException.ThrowIfNull(rows);

        var items = new List<AccountClassVocabularyItemDto>(rows.Count);
        var seenCodes = new HashSet<string>(StringComparer.Ordinal);

        foreach (var row in rows)
        {
            if (row is null)
                throw new InvalidDataException("The approved AccountClass vocabulary contains a null row.");

            ValidateRow(row);
            if (!seenCodes.Add(row.Code))
                throw new InvalidDataException($"The approved AccountClass vocabulary contains duplicate code '{row.Code}'.");

            JsonElement compatibilityContract;
            try
            {
                using var document = JsonDocument.Parse(row.CompatibilityContractJson);
                if (document.RootElement.ValueKind != JsonValueKind.Object)
                    throw new InvalidDataException(
                        $"AccountClass '{row.Code}' compatibility contract must be a JSON object.");
                compatibilityContract = document.RootElement.Clone();
            }
            catch (JsonException exception)
            {
                throw new InvalidDataException(
                    $"AccountClass '{row.Code}' compatibility contract contains invalid JSON.", exception);
            }

            items.Add(new AccountClassVocabularyItemDto(
                row.Code,
                row.DefinitionVersion,
                row.LabelFa,
                row.LabelEn,
                row.SemanticDefinition,
                row.StatementPlacement,
                compatibilityContract,
                row.OwnerDecisionRef,
                row.OwnerDecisionVersion,
                row.ArchitectureDecisionRef,
                row.ArchitectureDecisionVersion,
                row.SourceRef,
                row.SourceVersion,
                row.SourceLocator));
        }

        var ordered = items.OrderBy(item => item.Code, StringComparer.Ordinal).ToArray();
        return new AccountClassVocabularyCatalogResponse("AccountClassVocabulary/1.0", ordered.Length, ordered);
    }

    public async Task<AccountClassVocabularyItemDto> RequireApprovedAsync(
        DbConnection connection,
        DbTransaction transaction,
        string code,
        CancellationToken cancellationToken)
    {
        if (!IsValidCode(code))
            throw new ArgumentException(
                "AccountClass code must be an exact uppercase code matching [A-Z][A-Z0-9_]{1,63}.",
                nameof(code));

        var catalog = await GetApprovedCatalogAsync(connection, transaction, cancellationToken)
            .ConfigureAwait(false);
        return catalog.Items.SingleOrDefault(item => string.Equals(item.Code, code, StringComparison.Ordinal))
            ?? throw new AccountClassNotApprovedException(code);
    }

    private static void ValidateSession(
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(connection);
        ArgumentNullException.ThrowIfNull(transaction);
        cancellationToken.ThrowIfCancellationRequested();

        if (connection.State != ConnectionState.Open ||
            !ReferenceEquals(transaction.Connection, connection))
        {
            throw new InvalidOperationException(
                "AccountClass vocabulary reads require an open connection and its active transaction.");
        }
    }

    private static bool IsValidCode(string? code) =>
        code is not null && CodePattern.IsMatch(code);

    private static void ValidateRow(AccountClassVocabularyRow row)
    {
        if (!IsValidCode(row.Code) ||
            row.DefinitionVersion <= 0 ||
            string.IsNullOrWhiteSpace(row.LabelFa) ||
            row.LabelFa != row.LabelFa.Trim() ||
            string.IsNullOrWhiteSpace(row.LabelEn) ||
            row.LabelEn != row.LabelEn.Trim() ||
            string.IsNullOrWhiteSpace(row.SemanticDefinition) ||
            row.SemanticDefinition != row.SemanticDefinition.Trim() ||
            string.IsNullOrWhiteSpace(row.StatementPlacement) ||
            row.StatementPlacement != row.StatementPlacement.Trim() ||
            string.IsNullOrWhiteSpace(row.OwnerDecisionRef) ||
            row.OwnerDecisionVersion <= 0 ||
            string.IsNullOrWhiteSpace(row.ArchitectureDecisionRef) ||
            row.ArchitectureDecisionVersion <= 0 ||
            string.Equals(row.OwnerDecisionRef, row.ArchitectureDecisionRef, StringComparison.Ordinal) ||
            string.IsNullOrWhiteSpace(row.SourceRef) ||
            row.SourceVersion <= 0 ||
            string.IsNullOrWhiteSpace(row.SourceLocator) ||
            row.SourceLocator != row.SourceLocator.Trim())
        {
            throw new InvalidDataException(
                $"AccountClass vocabulary row '{row.Code}' is malformed or lacks distinct Owner/Architecture decisions and exact source provenance.");
        }

        if (string.IsNullOrWhiteSpace(row.CompatibilityContractJson))
            throw new InvalidDataException(
                $"AccountClass '{row.Code}' has no compatibility contract.");
    }
}
