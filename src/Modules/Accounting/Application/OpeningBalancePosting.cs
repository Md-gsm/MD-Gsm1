using System.Globalization;
using System.Numerics;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using MDGsm.Accounting.Domain;

namespace MDGsm.Accounting.Application;

public enum OpeningBalanceLineSide
{
    Debit = 1,
    Credit = 2
}

public enum OpeningBalanceDocumentKind
{
    Opening = 1,
    Correction = 2
}

public enum OpeningBalancePostingOutcome
{
    Created = 1,
    Replayed = 2,
    OpeningAlreadyExists = 3,
    IdempotencyConflict = 4,
    PeriodUnavailable = 5,
    AccountNotEligible = 6,
    InvalidInput = 7,
    RecoveryRequired = 8,
    Unavailable = 9
}

public sealed record OpeningBalanceLineInput(
    string AccountCode,
    OpeningBalanceLineSide Side,
    long AmountIrr,
    string SourceBalanceReference,
    string? DimensionsJson = null);

public sealed record OpeningBalancePostingRequest(
    Guid CommandId,
    Guid OrganizationId,
    Guid FiscalPeriodId,
    DateOnly DocumentDate,
    OpeningBalanceDocumentKind DocumentKind,
    Guid? CorrectionOfDocumentId,
    string SourceDocumentReference,
    string ActorReference,
    string AuditCorrelationReference,
    IReadOnlyList<OpeningBalanceLineInput> Lines);

public sealed record OpeningBalancePostingResult(
    OpeningBalancePostingOutcome Outcome,
    Guid? DocumentId,
    Guid? JournalId,
    Guid? ReceiptId,
    string? ReasonCode)
{
    public bool Succeeded =>
        Outcome is OpeningBalancePostingOutcome.Created or OpeningBalancePostingOutcome.Replayed;

    internal static OpeningBalancePostingResult Success(
        OpeningBalancePostingOutcome outcome,
        Guid documentId,
        Guid journalId,
        Guid receiptId)
    {
        if (outcome is not OpeningBalancePostingOutcome.Created and not OpeningBalancePostingOutcome.Replayed)
            throw new ArgumentOutOfRangeException(nameof(outcome));
        if (documentId == Guid.Empty || journalId == Guid.Empty || receiptId == Guid.Empty)
            throw new ArgumentException("Committed opening-balance identifiers are required.");
        return new(outcome, documentId, journalId, receiptId, null);
    }

    internal static OpeningBalancePostingResult Failure(
        OpeningBalancePostingOutcome outcome,
        string reasonCode)
    {
        if (outcome is OpeningBalancePostingOutcome.Created or OpeningBalancePostingOutcome.Replayed)
            throw new ArgumentOutOfRangeException(nameof(outcome));
        ArgumentException.ThrowIfNullOrWhiteSpace(reasonCode);
        return new(outcome, null, null, null, reasonCode);
    }
}

/// <summary>
/// Immutable application-to-infrastructure command. The identity and payload digest
/// are derived by the application layer, never supplied by a caller.
/// </summary>
public sealed record OpeningBalancePersistenceRequest(
    Guid CommandId,
    Guid OrganizationId,
    Guid FiscalPeriodId,
    DateOnly DocumentDate,
    OpeningBalanceDocumentKind DocumentKind,
    Guid? CorrectionOfDocumentId,
    string SourceDocumentReference,
    string ActorReference,
    string AuditCorrelationReference,
    string IdempotencyKey,
    string PayloadSha256,
    IReadOnlyList<OpeningBalancePersistenceLine> Lines);

public sealed record OpeningBalancePersistenceLine(
    int LineNumber,
    string AccountCode,
    OpeningBalanceLineSide Side,
    long AmountIrr,
    string SourceBalanceReference,
    string? DimensionsJson);

public interface IOpeningBalancePersistenceStore
{
    ValueTask<OpeningBalancePostingResult> CreateAndFinalizeAsync(
        OpeningBalancePersistenceRequest request,
        CancellationToken cancellationToken);
}

public interface IOpeningBalancePostingService
{
    ValueTask<OpeningBalancePostingResult> CreateAndFinalizeAsync(
        OpeningBalancePostingRequest request,
        CancellationToken cancellationToken = default);
}

/// <summary>
/// Validates and canonicalizes the narrow opening-balance workflow. This does not
/// consult or grant general 7B Posting rules and cannot enable an arbitrary FE event.
/// </summary>
public sealed class OpeningBalancePostingService(IOpeningBalancePersistenceStore store)
    : IOpeningBalancePostingService
{
    public async ValueTask<OpeningBalancePostingResult> CreateAndFinalizeAsync(
        OpeningBalancePostingRequest request,
        CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(request);
        cancellationToken.ThrowIfCancellationRequested();

        var validation = Validate(request, out var lines);
        if (validation is not null)
            return OpeningBalancePostingResult.Failure(OpeningBalancePostingOutcome.InvalidInput, validation);

        var postingPurpose = request.DocumentKind switch
        {
            OpeningBalanceDocumentKind.Opening => "OPENING_BALANCE",
            OpeningBalanceDocumentKind.Correction => "OPENING_BALANCE_CORRECTION",
            _ => throw new ArgumentOutOfRangeException(nameof(request.DocumentKind))
        };
        var identity = PostingIdentity.Create(
            "Accounting",
            request.SourceDocumentReference.Trim(),
            request.CommandId.ToString("D", CultureInfo.InvariantCulture),
            postingPurpose,
            "1",
            request.FiscalPeriodId.ToString("D", CultureInfo.InvariantCulture),
            request.CorrectionOfDocumentId?.ToString("D", CultureInfo.InvariantCulture));

        var fingerprint = ComputePayloadFingerprint(request, lines);
        var persistenceLines = lines.Select((line, index) => new OpeningBalancePersistenceLine(
            index + 1,
            line.AccountCode,
            line.Side,
            line.AmountIrr,
            line.SourceBalanceReference,
            line.DimensionsJson)).ToArray();

        var persistenceRequest = new OpeningBalancePersistenceRequest(
            request.CommandId,
            request.OrganizationId,
            request.FiscalPeriodId,
            request.DocumentDate,
            request.DocumentKind,
            request.CorrectionOfDocumentId,
            request.SourceDocumentReference.Trim(),
            request.ActorReference.Trim(),
            request.AuditCorrelationReference.Trim(),
            identity.IdempotencyKey,
            fingerprint,
            Array.AsReadOnly(persistenceLines));

        return await store.CreateAndFinalizeAsync(persistenceRequest, cancellationToken)
            .ConfigureAwait(false);
    }

    private static string? Validate(
        OpeningBalancePostingRequest request,
        out OpeningBalanceLineInput[] lines)
    {
        lines = Array.Empty<OpeningBalanceLineInput>();

        if (request.CommandId == Guid.Empty || request.OrganizationId == Guid.Empty ||
            request.FiscalPeriodId == Guid.Empty)
            return "opening_balance_identifiers_required";
        if (!Enum.IsDefined(request.DocumentKind))
            return "opening_balance_document_kind_invalid";
        if (request.DocumentKind == OpeningBalanceDocumentKind.Opening && request.CorrectionOfDocumentId is not null)
            return "opening_balance_unexpected_correction_reference";
        if (request.DocumentKind == OpeningBalanceDocumentKind.Correction &&
            (request.CorrectionOfDocumentId is null || request.CorrectionOfDocumentId == Guid.Empty))
            return "opening_balance_correction_reference_required";
        if (request.DocumentKind == OpeningBalanceDocumentKind.Correction &&
            request.CorrectionOfDocumentId == request.CommandId)
            return "opening_balance_self_correction_forbidden";
        if (string.IsNullOrWhiteSpace(request.SourceDocumentReference) ||
            string.IsNullOrWhiteSpace(request.ActorReference) ||
            string.IsNullOrWhiteSpace(request.AuditCorrelationReference) ||
            ContainsControlCharacters(request.SourceDocumentReference) ||
            ContainsControlCharacters(request.ActorReference) ||
            ContainsControlCharacters(request.AuditCorrelationReference))
            return "opening_balance_source_actor_and_audit_references_required";
        if (request.Lines is null || request.Lines.Count < 2)
            return "opening_balance_requires_at_least_two_lines";

        var materialized = request.Lines.ToArray();
        foreach (var line in materialized)
        {
            if (line is null || !IsCanonicalAccountCode(line.AccountCode) ||
                string.Equals(line.AccountCode, "110809", StringComparison.Ordinal))
                return "opening_balance_account_code_invalid";
            if (!Enum.IsDefined(line.Side) || line.AmountIrr <= 0)
                return "opening_balance_line_side_or_amount_invalid";
            if (string.IsNullOrWhiteSpace(line.SourceBalanceReference) ||
                line.SourceBalanceReference != line.SourceBalanceReference.Trim() ||
                ContainsControlCharacters(line.SourceBalanceReference))
                return "opening_balance_source_balance_evidence_required";
            if (line.DimensionsJson is not null && !IsJsonObject(line.DimensionsJson))
                return "opening_balance_dimensions_invalid";
        }

        lines = materialized
            .OrderBy(line => line.AccountCode, StringComparer.Ordinal)
            .ThenBy(line => line.Side)
            .ThenBy(line => line.SourceBalanceReference, StringComparer.Ordinal)
            .ThenBy(line => line.DimensionsJson, StringComparer.Ordinal)
            .ThenBy(line => line.AmountIrr)
            .ToArray();

        var debits = lines.Where(line => line.Side == OpeningBalanceLineSide.Debit)
            .Aggregate(BigInteger.Zero, (sum, line) => sum + line.AmountIrr);
        var credits = lines.Where(line => line.Side == OpeningBalanceLineSide.Credit)
            .Aggregate(BigInteger.Zero, (sum, line) => sum + line.AmountIrr);
        if (debits <= BigInteger.Zero || credits <= BigInteger.Zero || debits != credits ||
            debits > long.MaxValue || credits > long.MaxValue)
            return "opening_balance_debit_credit_totals_must_balance_within_irr_range";

        return null;
    }

    private static string ComputePayloadFingerprint(
        OpeningBalancePostingRequest request,
        IReadOnlyList<OpeningBalanceLineInput> lines)
    {
        var builder = new StringBuilder(512);
        AppendField(builder, "MDGSM-OPENING-BALANCE-PAYLOAD");
        AppendField(builder, "1");
        AppendField(builder, request.CommandId.ToString("D", CultureInfo.InvariantCulture));
        AppendField(builder, request.OrganizationId.ToString("D", CultureInfo.InvariantCulture));
        AppendField(builder, request.FiscalPeriodId.ToString("D", CultureInfo.InvariantCulture));
        AppendField(builder, request.DocumentDate.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture));
        AppendField(builder, request.DocumentKind.ToString());
        AppendField(builder, request.CorrectionOfDocumentId?.ToString("D", CultureInfo.InvariantCulture) ?? string.Empty);
        AppendField(builder, request.SourceDocumentReference.Trim());
        AppendField(builder, request.ActorReference.Trim());
        AppendField(builder, request.AuditCorrelationReference.Trim());
        AppendField(builder, lines.Count.ToString(CultureInfo.InvariantCulture));
        foreach (var line in lines)
        {
            AppendField(builder, line.AccountCode);
            AppendField(builder, line.Side.ToString().ToUpperInvariant());
            AppendField(builder, line.AmountIrr.ToString(CultureInfo.InvariantCulture));
            AppendField(builder, line.SourceBalanceReference.Trim());
            AppendField(builder, line.DimensionsJson ?? string.Empty);
        }

        return Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(builder.ToString()))).ToLowerInvariant();
    }

    private static void AppendField(StringBuilder builder, string value) =>
        builder.Append(value.Length.ToString(CultureInfo.InvariantCulture))
            .Append(':')
            .Append(value);

    private static bool IsCanonicalAccountCode(string? value) =>
        value is { Length: >= 4 and <= 6 } &&
        value.All(char.IsAsciiDigit) &&
        value[0] != '0';

    private static bool ContainsControlCharacters(string value) =>
        value.Any(char.IsControl);

    private static bool IsJsonObject(string value)
    {
        try
        {
            using var document = JsonDocument.Parse(value);
            return document.RootElement.ValueKind == JsonValueKind.Object;
        }
        catch (JsonException)
        {
            return false;
        }
    }
}
