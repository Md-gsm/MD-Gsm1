using MDGsm.Organization.Application;
using MDGsm.Organization.Domain;
using Npgsql;

namespace MDGsm.Organization.Infrastructure;

/// <summary>
/// Reads the latest resource-bound retention classification and trusted time anchors
/// from Migration 0018 using one SQL statement and the caller's exact transaction.
/// It never writes, invents a schedule, classifies a record, or authorizes disposal.
/// </summary>
public sealed class PostgresOrganizationRetentionEvidenceReader : IOrganizationRetentionEvidenceReader
{
    private const string ReadLatestEvidenceSql = """
        WITH latest_classification AS (
            SELECT ce.classification_evidence_id,
                   ce.resource_kind,
                   ce.resource_id,
                   ce.schedule_id,
                   ce.schedule_version,
                   ce.approval_reference,
                   ce.approved_by_reference,
                   ce.approved_at_utc,
                   ce.legal_classification_confirmed,
                   s.authority_status
              FROM organization.retention_classification_evidence ce
              JOIN organization.retention_schedules s
                ON s.schedule_id = ce.schedule_id
               AND s.schedule_version = ce.schedule_version
             WHERE ce.resource_kind = @resource_kind
               AND ce.resource_id = @resource_id
             ORDER BY ce.classification_version DESC
             LIMIT 1
        ),
        latest_trigger AS (
            SELECT trigger_evidence_id,
                   classification_evidence_id,
                   financial_year_end_utc,
                   sensitive_change_recorded_at_utc,
                   record_created_at_utc,
                   approved_event_closed_at_utc,
                   is_linked_to_commercial_financial_evidence
              FROM organization.retention_trigger_evidence
             WHERE resource_kind = @resource_kind
               AND resource_id = @resource_id
             ORDER BY trigger_version DESC
             LIMIT 1
        )
        SELECT lc.classification_evidence_id,
               lc.schedule_version,
               lc.approval_reference,
               lc.approved_by_reference,
               lc.approved_at_utc,
               lc.legal_classification_confirmed,
               lc.authority_status,
               COALESCE(classes.record_classes, ARRAY[]::smallint[]) AS record_classes,
               COALESCE(classes.schedule_rules_match, false) AS schedule_rules_match,
               lt.trigger_evidence_id,
               lt.classification_evidence_id,
               lt.financial_year_end_utc,
               lt.sensitive_change_recorded_at_utc,
               lt.record_created_at_utc,
               lt.approved_event_closed_at_utc,
               COALESCE(lt.is_linked_to_commercial_financial_evidence, false)
          FROM (SELECT 1) AS singleton
          LEFT JOIN latest_classification lc ON true
          LEFT JOIN LATERAL (
              SELECT array_agg(cc.record_class ORDER BY cc.record_class) AS record_classes,
                     COALESCE(bool_and(COALESCE(
                         (cc.record_class = 1 AND sr.trigger_kind = 'FINANCIAL_YEAR_END'
                             AND sr.retention_period_years = 10)
                         OR (cc.record_class = 2 AND sr.trigger_kind = 'SENSITIVE_CHANGE'
                             AND sr.retention_period_years = 10)
                         OR (cc.record_class = 3 AND sr.trigger_kind = 'RECORD_CREATED_OR_APPROVED_CLOSED'
                             AND sr.retention_period_years = 2)
                         OR (cc.record_class = 4 AND sr.trigger_kind = 'AUTHORITY_RELEASE'
                             AND sr.retention_period_years IS NULL),
                         false
                     )), false) AS schedule_rules_match
                FROM organization.retention_classification_classes cc
                LEFT JOIN organization.retention_schedule_rules sr
                  ON sr.schedule_id = cc.schedule_id
                 AND sr.record_class = cc.record_class
               WHERE cc.classification_evidence_id = lc.classification_evidence_id
                 AND cc.resource_kind = @resource_kind
                 AND cc.resource_id = @resource_id
          ) classes ON true
          LEFT JOIN latest_trigger lt ON true;
        """;

    public async ValueTask<OrganizationRetentionEvidence?> ReadAsync(
        OrganizationResourceReference resource,
        IOrganizationTransaction transaction,
        CancellationToken cancellationToken)
    {
        ArgumentNullException.ThrowIfNull(resource);
        var postgres = PostgresOrganizationTransactionGuard.Require(transaction);

        await using var command = new NpgsqlCommand(
            ReadLatestEvidenceSql, postgres.Connection, postgres.Transaction);
        command.Parameters.AddWithValue("resource_kind", (short)resource.Kind);
        command.Parameters.AddWithValue("resource_id", resource.Id);

        await using var reader = await command.ExecuteReaderAsync(cancellationToken);
        if (!await reader.ReadAsync(cancellationToken))
            throw new InvalidOperationException("Retention evidence query did not return its singleton result row.");

        var classificationId = reader.IsDBNull(0) ? (Guid?)null : reader.GetGuid(0);
        var triggerId = reader.IsDBNull(9) ? (Guid?)null : reader.GetGuid(9);
        if (!classificationId.HasValue && !triggerId.HasValue)
            return null;

        OrganizationRetentionClassificationEvidence? classification = null;
        if (classificationId.HasValue)
        {
            var scheduleVersion = reader.GetString(1);
            var approvalReference = reader.GetString(2);
            var approvedBy = reader.GetString(3);
            var approvedAt = reader.GetFieldValue<DateTimeOffset>(4);
            var legalClassificationConfirmed = reader.GetBoolean(5);
            var authorityStatus = reader.GetString(6);
            var rawClasses = reader.GetFieldValue<short[]>(7);
            var scheduleRulesMatch = reader.GetBoolean(8);

            if (rawClasses.Length == 0)
                throw new InvalidOperationException("Persisted retention classification has no class rows.");
            if (StringComparer.Ordinal.Equals(
                    scheduleVersion, OrganizationRetentionPolicyEvaluator.AcceptedScheduleVersion)
                && !scheduleRulesMatch)
                throw new InvalidOperationException("Persisted retention schedule rules do not match the accepted evaluator contract.");
            if (legalClassificationConfirmed
                && !StringComparer.Ordinal.Equals(authorityStatus, "AUTHORITY_APPROVED"))
                throw new InvalidOperationException("Legal classification is marked confirmed without an authority-approved schedule.");

            var classes = rawClasses.Select(value => (OrganizationRetentionClass)value).ToArray();
            if (classes.Any(value => !Enum.IsDefined(value) || value == OrganizationRetentionClass.Unclassified))
                throw new InvalidOperationException("Persisted retention evidence contains an invalid or Unclassified class row.");

            classification = OrganizationRetentionClassificationEvidence.Create(
                classes,
                scheduleVersion,
                approvalReference,
                approvedBy,
                approvedAt,
                legalClassificationConfirmed);
        }

        var triggerClassificationId = reader.IsDBNull(10) ? (Guid?)null : reader.GetGuid(10);
        if (triggerId.HasValue
            && (classificationId.HasValue != triggerClassificationId.HasValue
                || (classificationId.HasValue && triggerClassificationId!.Value != classificationId.Value)))
            throw new InvalidOperationException("Latest retention trigger evidence is not bound to the latest classification version.");

        return OrganizationRetentionEvidence.Create(
            resource,
            classification,
            ReadNullableUtc(reader, 11),
            ReadNullableUtc(reader, 12),
            ReadNullableUtc(reader, 13),
            ReadNullableUtc(reader, 14),
            reader.GetBoolean(15));
    }

    private static DateTimeOffset? ReadNullableUtc(NpgsqlDataReader reader, int ordinal) =>
        reader.IsDBNull(ordinal) ? null : reader.GetFieldValue<DateTimeOffset>(ordinal);
}
