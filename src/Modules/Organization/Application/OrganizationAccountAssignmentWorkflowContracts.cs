using System.Data.Common;
using MDGsm.Organization.Contracts;

namespace MDGsm.Organization.Application;

public enum OrganizationAssignmentAction
{
    Grant = 1,
    Change = 2,
    Revoke = 3
}

public sealed record OrganizationAccountAssignmentRequestCommand(
    Guid TargetAccountId,
    OrganizationAccountAssignmentKind AssignmentKind,
    OrganizationAssignmentAction Action,
    Guid ResourceId,
    Guid? CurrentAssignmentId,
    Guid? ExpectedResourceId,
    Guid CorrelationId,
    string Reason);

public sealed record OrganizationAccountAssignmentDecisionCommand(
    Guid RequestId,
    Guid CorrelationId,
    string Reason);

public sealed record OrganizationAccountAssignmentWorkflowReceipt(
    Guid RequestId,
    string StatusCode,
    Guid? ResultAssignmentId,
    bool IsReplay);

public sealed record OrganizationAccountAssignmentRequestView(
    Guid RequestId,
    Guid OrganizationId,
    Guid TargetAccountId,
    OrganizationAccountAssignmentKind AssignmentKind,
    OrganizationAssignmentAction Action,
    Guid ResourceId,
    Guid? CurrentAssignmentId,
    Guid? ExpectedResourceId,
    Guid RequestedByAccountId,
    string Reason,
    DateTimeOffset RequestedAtUtc,
    DateTimeOffset ExpiresAtUtc,
    string StatusCode);

public interface IOrganizationAccountAssignmentWorkflow
{
    Task<OrganizationAccountAssignmentWorkflowReceipt> RequestAsync(
        OrganizationAccountAssignmentRequestCommand command,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken);

    Task<OrganizationAccountAssignmentWorkflowReceipt> ApproveAsync(
        OrganizationAccountAssignmentDecisionCommand command,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken);

    Task<OrganizationAccountAssignmentWorkflowReceipt> RejectAsync(
        OrganizationAccountAssignmentDecisionCommand command,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken);

    Task<IReadOnlyList<OrganizationAccountAssignmentRequestView>> ReadPendingAsync(
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken);
}

public enum OrganizationAccountAccessUserAuthorizationStatus
{
    Allowed = 1,
    Denied = 2,
    Unavailable = 3
}

public sealed record OrganizationAccountAccessUserAuthorizationDecision(
    OrganizationAccountAccessUserAuthorizationStatus Status,
    Guid? ActorAccountId,
    Guid? SessionId,
    long? CredentialVersion,
    string ReasonCode)
{
    public bool IsAllowed =>
        Status == OrganizationAccountAccessUserAuthorizationStatus.Allowed
        && ActorAccountId is { } actor && actor != Guid.Empty
        && SessionId is { } session && session != Guid.Empty
        && CredentialVersion is > 0;
}

public interface IOrganizationAccountAccessUserAuthorization
{
    ValueTask<OrganizationAccountAccessUserAuthorizationDecision> AuthorizePermissionInTransactionAsync(
        string permissionKey,
        DbConnection connection,
        DbTransaction transaction,
        CancellationToken cancellationToken);
}

public interface IOrganizationAccountAccessAuditOutbox
{
    ValueTask EnqueueAsync(
        DbConnection connection,
        DbTransaction transaction,
        OrganizationHistoryRecord record,
        CancellationToken cancellationToken);
}
