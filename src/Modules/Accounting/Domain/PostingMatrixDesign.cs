using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Text.Json;

namespace MDGsm.Accounting.Domain;

public sealed class PostingMatrixDesignDocument
{
    public int SchemaVersion { get; init; }
    public string MatrixId { get; init; } = string.Empty;
    public int Version { get; init; }
    public string Authority { get; init; } = string.Empty;
    public string DesignStatus { get; init; } = string.Empty;
    public string PostingRelease { get; init; } = string.Empty;
    public bool RuntimePostingEnabled { get; init; }
    public int AcceptedPositivePostingRules { get; init; }
    public int ExpectedEventCount { get; init; }
    public IReadOnlyList<string> RequiredFields { get; init; } = Array.Empty<string>();
    public IReadOnlyList<PostingMatrixSourceEvidence> SourceEvidence { get; init; } = Array.Empty<PostingMatrixSourceEvidence>();
    public IReadOnlyList<PostingMatrixEventDesign> Events { get; init; } = Array.Empty<PostingMatrixEventDesign>();
}

public sealed record PostingMatrixSourceEvidence(
    string Reference, int Version, string Kind, string Status);

public sealed class PostingMatrixEventDesign
{
    public string EventCode { get; init; } = string.Empty;
    public string EventName { get; init; } = string.Empty;
    public string EventNameFa { get; init; } = string.Empty;
    public string TestId { get; init; } = string.Empty;
    public string OpenIssueId { get; init; } = string.Empty;
    public string ScopeClassification { get; init; } = string.Empty;
    public string EventDisposition { get; init; } = string.Empty;
    public string DesignStatus { get; init; } = string.Empty;
    public string PostingEligibility { get; init; } = string.Empty;
    public string? PostingRuleId { get; init; }
    public bool AcceptedPositivePostingRule { get; init; }
    public string TriggerPolicy { get; init; } = string.Empty;
    public IReadOnlyList<string> SourceRefs { get; init; } = Array.Empty<string>();
    public IReadOnlyList<string> DecisionRefs { get; init; } = Array.Empty<string>();
    public IReadOnlyList<string> ProposalRefs { get; init; } = Array.Empty<string>();
    public IReadOnlyDictionary<string, PostingMatrixFieldDisposition> Fields { get; init; }
        = new Dictionary<string, PostingMatrixFieldDisposition>();
    public IReadOnlyList<PostingMatrixLineDisposition> Lines { get; init; } = Array.Empty<PostingMatrixLineDisposition>();
    public IReadOnlyList<PostingMatrixAccountCandidate> AccountCandidates { get; init; } = Array.Empty<PostingMatrixAccountCandidate>();
    public string Notes { get; init; } = string.Empty;
}

public sealed record PostingMatrixFieldDisposition(
    string Status,
    string Value,
    IReadOnlyList<string> Blockers,
    IReadOnlyList<string> Sources,
    IReadOnlyList<string> Decisions);

public sealed record PostingMatrixLineDisposition(
    string Side,
    string Status,
    string? AccountCode,
    string ConditionId,
    string AmountBasis,
    IReadOnlyList<string> CandidateAccountCodes,
    IReadOnlyList<string> Blockers);

public sealed record PostingMatrixAccountCandidate(
    string AccountCode,
    string Disposition,
    string MappingSide,
    string Rationale,
    bool PostingEligible);

public sealed record PostingMatrixDesignEvaluation(
    string EventCode,
    string Status,
    PostingMatrixEventDesign? Event,
    IReadOnlyList<string> BlockReasons)
{
    public bool PostingAllowed => false;
}

public static class PostingMatrixDesignCatalog
{
    private const string ResourceName = "MDGsm.Accounting.Domain.PostingMatrix.coa-7b-v2.json";
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNameCaseInsensitive = true
    };

    private static readonly string[] RequiredFieldNames =
    [
        "FEId", "EventName", "SourceEvent", "Trigger", "Preconditions", "RecognitionTime", "SourceDocument",
        "DebitAccountCode", "DebitCondition", "CreditAccountCode", "CreditCondition", "AmountBasis", "CostBasis",
        "TaxMode", "SubledgerUpdates", "Dimensions", "InventoryEffect", "PartyEffect", "PostingIdentity",
        "IdempotencyKey", "ReversalRule", "PeriodRule", "AtomicityBoundary", "RetryBehavior", "Authorization",
        "AuditEvents", "TestCaseIDs", "EvidenceRequirements", "SourceRefs", "DesignStatus", "OpenIssueIDs"
    ];

    private static readonly string[] R2Events = ["FE-24", "FE-25", "FE-26", "FE-31", "FE-32", "FE-37"];

    public static PostingMatrixDesignDocument Load()
    {
        using var stream = typeof(PostingMatrixDesignCatalog).Assembly.GetManifestResourceStream(ResourceName)
            ?? throw new InvalidDataException("The versioned 7B posting-matrix design resource is missing.");
        var document = JsonSerializer.Deserialize<PostingMatrixDesignDocument>(stream, JsonOptions)
            ?? throw new InvalidDataException("The versioned 7B posting-matrix design resource is invalid.");
        Validate(document);
        return document;
    }

    public static PostingMatrixDesignEvaluation Evaluate(string? eventCode)
    {
        if (string.IsNullOrWhiteSpace(eventCode))
            return new("UNKNOWN", "BLOCKED", null, ["UNKNOWN_FINANCIAL_EVENT"]);

        var document = Load();
        var item = document.Events.SingleOrDefault(x =>
            string.Equals(x.EventCode, eventCode, StringComparison.Ordinal));
        return item is null
            ? new(eventCode, "BLOCKED", null, ["UNKNOWN_FINANCIAL_EVENT"])
            : new(item.EventCode, "BLOCKED", item,
                ["POSTING_RELEASE_NOT_GRANTED", "NO_ACCEPTED_POSITIVE_POSTING_RULE", "EVENT_DESIGN_BLOCKERS_REMAIN"]);
    }

    public static void Validate(PostingMatrixDesignDocument document)
    {
        ArgumentNullException.ThrowIfNull(document);
        if (document.SchemaVersion != 1 ||
            !string.Equals(document.MatrixId, "MDG-COA-7B-POSTING-MATRIX", StringComparison.Ordinal) ||
            document.Version != 2 ||
            !string.Equals(document.Authority, "MDG-ARCH-MASTER-001 v3.0.4", StringComparison.Ordinal) ||
            !string.Equals(document.DesignStatus, "DESIGN_COMPLETE_WITH_BLOCKERS", StringComparison.Ordinal) ||
            !string.Equals(document.PostingRelease, "NOT_GRANTED", StringComparison.Ordinal) ||
            document.RuntimePostingEnabled ||
            document.AcceptedPositivePostingRules != 0 ||
            document.ExpectedEventCount != 39)
            throw new InvalidDataException("The 7B matrix identity or fail-closed design boundary is invalid.");

        if (!document.RequiredFields.SequenceEqual(RequiredFieldNames, StringComparer.Ordinal))
            throw new InvalidDataException("The 7B matrix required-field contract is incomplete or out of order.");

        var expectedEvents = Enumerable.Range(1, 38).Select(x => $"FE-{x:00}").ToList();
        expectedEvents.Insert(10, "FE-10b");
        if (document.Events.Count != 39 ||
            !document.Events.Select(x => x.EventCode).SequenceEqual(expectedEvents, StringComparer.Ordinal))
            throw new InvalidDataException("The 7B matrix must contain the exact 39-event canonical sequence.");

        var evidenceRefs = document.SourceEvidence.Select(x => x.Reference).ToHashSet(StringComparer.Ordinal);
        foreach (var required in new[]
        {
            "MDG-ARCH-MASTER-001-V3.0.4", "WP06-7B-v0.2", "WP06-7C-v0.4", "WP06-7D-v0.2",
            "OWN-7C-043", "OWN-FE-01-02-001", "OWN-INV-018-v1.1",
            "SALES-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "REPAIROPERATIONS-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.2",
            "INVENTORY-SOURCE-EVENT-CONTRACT-PROPOSAL-001-v0.4",
            "COA-STAGE1-CONFLICT-RESOLUTION-OWNER-001",
            "COA-STAGE1-REMAINING-ACTIVATION-OWNER-001"
        })
        {
            if (!evidenceRefs.Contains(required))
                throw new InvalidDataException($"The 7B matrix evidence reference {required} is missing.");
        }

        foreach (var proposal in document.SourceEvidence.Where(x => x.Kind == "SOURCE_PROPOSAL"))
        {
            if (!string.Equals(proposal.Status, "PROPOSAL_ONLY", StringComparison.Ordinal))
                throw new InvalidDataException("Unaccepted source-module proposals cannot be promoted to accepted evidence.");
        }

        foreach (var item in document.Events)
        {
            if (!string.Equals(item.PostingEligibility, "BLOCKED", StringComparison.Ordinal) ||
                item.PostingRuleId is not null ||
                item.AcceptedPositivePostingRule ||
                item.Lines.Count != 2 ||
                item.Fields.Count != RequiredFieldNames.Length ||
                !RequiredFieldNames.All(item.Fields.ContainsKey) ||
                item.SourceRefs.Count == 0 ||
                item.DecisionRefs.Count == 0 ||
                !string.Equals(item.TestId, item.Fields["TestCaseIDs"].Value, StringComparison.Ordinal) ||
                !string.Equals(item.OpenIssueId, item.Fields["OpenIssueIDs"].Value, StringComparison.Ordinal))
                throw new InvalidDataException($"The 7B event {item.EventCode} is incomplete or not Posting-blocked.");

            if (item.ScopeClassification == "R2")
            {
                if (!R2Events.Contains(item.EventCode, StringComparer.Ordinal) ||
                    item.EventDisposition != "SCOPE_BLOCKED_R1" ||
                    item.DesignStatus != "DESIGN_COMPLETE_R2_DEFERRED")
                    throw new InvalidDataException($"The R2 boundary for {item.EventCode} is invalid.");
            }
            else if (item.ScopeClassification != "R1" ||
                     item.EventDisposition != "POSTING_BLOCKED" ||
                     item.DesignStatus != "DESIGN_COMPLETE_WITH_BLOCKERS")
            {
                throw new InvalidDataException($"The R1 boundary for {item.EventCode} is invalid.");
            }

            foreach (var fieldName in RequiredFieldNames)
            {
                var field = item.Fields[fieldName];
                if (string.IsNullOrWhiteSpace(field.Status) ||
                    string.IsNullOrWhiteSpace(field.Value) ||
                    field.Sources.Count == 0 ||
                    field.Decisions.Count == 0 ||
                    (field.Status is "BLOCKED" or "PARTIAL" && field.Blockers.Count == 0))
                    throw new InvalidDataException($"The 7B field {item.EventCode}/{fieldName} lacks a disposition or evidence.");
            }

            if (!item.Lines.Any(x => x.Side == "DEBIT") ||
                !item.Lines.Any(x => x.Side == "CREDIT") ||
                item.Lines.Any(x => x.Status != "BLOCKED" || x.AccountCode is not null ||
                                    x.CandidateAccountCodes.Count != 0 || x.Blockers.Count == 0))
                throw new InvalidDataException($"The 7B event {item.EventCode} contains a positive or incomplete line mapping.");

            if (item.AccountCandidates.Any(x => x.MappingSide != "UNASSIGNED" ||
                                                x.PostingEligible ||
                                                x.AccountCode is "110809" or "2115" ||
                                                string.IsNullOrWhiteSpace(x.Rationale)))
                throw new InvalidDataException($"The 7B event {item.EventCode} has an invalid or activated candidate account.");
        }

        if (!document.Events.Where(x => x.ScopeClassification == "R2")
                .Select(x => x.EventCode).OrderBy(x => x, StringComparer.Ordinal)
                .SequenceEqual(R2Events.OrderBy(x => x, StringComparer.Ordinal), StringComparer.Ordinal))
            throw new InvalidDataException("The R2 event set is not exact.");

        ValidateStage1DecisionReconciliation(document);
    }

    private static void ValidateStage1DecisionReconciliation(PostingMatrixDesignDocument document)
    {
        var allCandidates = document.Events.SelectMany(x => x.AccountCandidates).ToArray();
        if (allCandidates.Any(x => x.Disposition is "INACTIVE" or "INACTIVE_R1"))
            throw new InvalidDataException(
                "Migration 0051 sets all 81 usable accounts ACTIVE; no event candidate may encode lifecycle INACTIVE.");

        var fe13 = document.Events.Single(x => x.EventCode == "FE-13");
        foreach (var code in new[] { "4201", "4202", "4203" })
        {
            var candidate = fe13.AccountCandidates.Single(x => x.AccountCode == code);
            if (candidate.Disposition != "DRAFT" || candidate.MappingSide != "UNASSIGNED" ||
                candidate.PostingEligible || !candidate.Rationale.Contains("design", StringComparison.OrdinalIgnoreCase))
                throw new InvalidDataException(
                    $"FE-13 {code} must retain its approved design role without Canonical/Posting promotion.");
        }

        var fe16 = document.Events.Single(x => x.EventCode == "FE-16");
        var historicalInventory = fe16.AccountCandidates.Single(x => x.AccountCode == "620201");
        if (historicalInventory.Disposition != "CANONICAL_BLOCKED" ||
            historicalInventory.MappingSide != "UNASSIGNED" || historicalInventory.PostingEligible ||
            !historicalInventory.Rationale.Contains("account_status=ACTIVE", StringComparison.Ordinal))
            throw new InvalidDataException("FE-16 must distinguish 620201 lifecycle ACTIVE from Canonical/No Posting.");

        var fe20 = document.Events.Single(x => x.EventCode == "FE-20");
        var restrictedPayable = fe20.AccountCandidates.Single(x => x.AccountCode == "2102");
        if (restrictedPayable.Disposition != "CANONICAL_BLOCKED" ||
            restrictedPayable.MappingSide != "UNASSIGNED" || restrictedPayable.PostingEligible ||
            !restrictedPayable.Rationale.Contains("account_status=ACTIVE", StringComparison.Ordinal))
            throw new InvalidDataException("FE-20 must distinguish 2102 lifecycle ACTIVE from Canonical/No Posting.");

        foreach (var code in new[] { "FE-09", "FE-32" })
        {
            var item = document.Events.Single(x => x.EventCode == code);
            var restrictedWip = item.AccountCandidates.Single(x => x.AccountCode == "110807");
            if (restrictedWip.Disposition != "CANONICAL_BLOCKED" ||
                restrictedWip.MappingSide != "UNASSIGNED" || restrictedWip.PostingEligible ||
                !restrictedWip.Rationale.Contains("account_status=ACTIVE", StringComparison.Ordinal))
                throw new InvalidDataException(
                    $"{code} must keep 110807 lifecycle ACTIVE while retaining its Canonical/No Posting restriction.");
        }

        var fe38 = document.Events.Single(x => x.EventCode == "FE-38");
        foreach (var code in new[] { "3101", "3102", "3103", "3104", "3105" })
        {
            var candidate = fe38.AccountCandidates.Single(x => x.AccountCode == code);
            if (candidate.Disposition != "UNRESOLVED" || candidate.MappingSide != "UNASSIGNED" ||
                candidate.PostingEligible ||
                !candidate.Rationale.Contains("Owner-approved role", StringComparison.Ordinal))
                throw new InvalidDataException(
                    $"FE-38 {code} must distinguish accepted equity design from unresolved event mapping.");
        }

        foreach (var eventCode in new[] { "FE-06", "FE-13", "FE-16", "FE-20", "FE-27", "FE-38" })
        {
            var item = document.Events.Single(x => x.EventCode == eventCode);
            if (!item.DecisionRefs.Contains("COA-STAGE1-CONFLICT-RESOLUTION-OWNER-001", StringComparer.Ordinal))
                throw new InvalidDataException($"The approved Stage 1 decision lineage is missing from {eventCode}.");
        }

        foreach (var eventCode in new[] { "FE-06", "FE-13", "FE-20", "FE-27", "FE-38" })
        {
            var item = document.Events.Single(x => x.EventCode == eventCode);
            if (!item.DecisionRefs.Contains("COA-STAGE1-REMAINING-ACTIVATION-OWNER-001", StringComparer.Ordinal))
                throw new InvalidDataException($"The supplemental owner decision lineage is missing from {eventCode}.");
        }
    }
    }
}
