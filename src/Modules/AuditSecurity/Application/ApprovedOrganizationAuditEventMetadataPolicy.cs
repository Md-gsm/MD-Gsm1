using MDGsm.AuditSecurity.Domain;

namespace MDGsm.AuditSecurity.Application;

/// <summary>
/// The v1 Organization Audit Event allow-list. Only a distinct approver Account identifier
/// may accompany approved decision and approved assignment mutation events.
/// All other modules and event types remain empty-metadata-only.
/// </summary>
public sealed class ApprovedOrganizationAuditEventMetadataPolicy : IAuditEventMetadataPolicy
{
    private static readonly IReadOnlySet<string> OrganizationEventTypes = new HashSet<string>(
        [
            "organization.first.run.root.created",
            "organization.first.run.shop.unit.created",
            "organization.first.run.main.branch.created",
            "organization.first.run.default.warehouse.created",
            "organization.first.run.product.owner.direct.branch.assignment.created",
            "organization.first.run.product.owner.direct.warehouse.assignment.created",
            "organization.account.assignment.approval.requested",
            "organization.account.assignment.approval.approved",
            "organization.account.assignment.approval.rejected",
            "organization.account.assignment.approval.expired",
            "organization.account.branch.assignment.created",
            "organization.account.branch.assignment.changed",
            "organization.account.branch.assignment.revoked",
            "organization.account.warehouse.assignment.created",
            "organization.account.warehouse.assignment.changed",
            "organization.account.warehouse.assignment.revoked"
        ],
        StringComparer.Ordinal);

    private static readonly IReadOnlySet<string> AttributionEvents = new HashSet<string>(
        [
            "organization.account.assignment.approval.approved",
            "organization.account.assignment.approval.rejected"
        ],
        StringComparer.Ordinal);

    private static readonly IReadOnlySet<string> AssignmentMutationEvents = new HashSet<string>(
        [
            "organization.account.branch.assignment.created",
            "organization.account.branch.assignment.changed",
            "organization.account.branch.assignment.revoked",
            "organization.account.warehouse.assignment.created",
            "organization.account.warehouse.assignment.changed",
            "organization.account.warehouse.assignment.revoked"
        ],
        StringComparer.Ordinal);

    public bool IsApproved(AuditEventIntent intent, out string reasonCode)
    {
        ArgumentNullException.ThrowIfNull(intent);
        if (!StringComparer.Ordinal.Equals(intent.SourceModuleCode, "organization"))
        {
            var allowed = intent.Metadata.Count == 0;
            reasonCode = allowed ? "empty_metadata_allowed" : "metadata_not_allowed_for_source";
            return allowed;
        }

        if (!OrganizationEventTypes.Contains(intent.EventTypeCode))
        {
            reasonCode = "organization_event_type_not_registered";
            return false;
        }

        if (AttributionEvents.Contains(intent.EventTypeCode))
        {
            var valid = HasExactApprover(intent.Metadata);
            reasonCode = valid ? "approved_second_approver_attribution" : "distinct_approver_metadata_required";
            return valid;
        }

        if (AssignmentMutationEvents.Contains(intent.EventTypeCode))
        {
            var allowed = intent.Metadata.Count == 0 || HasExactApprover(intent.Metadata);
            reasonCode = allowed ? "assignment_metadata_approved" : "assignment_metadata_not_approved";
            return allowed;
        }

        var empty = intent.Metadata.Count == 0;
        reasonCode = empty ? "empty_metadata_allowed" : "metadata_not_allowed_for_event";
        return empty;
    }

    private static bool HasExactApprover(IReadOnlyDictionary<string, string> metadata)
    {
        if (metadata.Count != 1
            || !metadata.TryGetValue("approver_account_id", out var value)
            || !Guid.TryParseExact(value, "D", out var id)
            || id == Guid.Empty)
            return false;
        return StringComparer.Ordinal.Equals(value, id.ToString("D"));
    }
}
