using System;
using System.Collections.Generic;
using System.Data.Common;
using System.Threading;
using System.Threading.Tasks;
using System.Data.Common;
using MDGsm.Organization.Application;
using MDGsm.Organization.Domain;

namespace MDGsm.Infrastructure.AuditSecurity;

/// <summary>
/// Default fail-closed composition until Organization/AuditSecurity/Platform/Security
/// accept the event catalog, stream identity, source schema and WG-0 custody.
/// </summary>
public sealed class UnavailableOrganizationFirstRunAuditOutbox : IOrganizationFirstRunAuditOutbox
{
    public Task EnqueueAsync(
        DbConnection connection,
        DbTransaction transaction,
        IReadOnlyList<OrganizationHistoryRecord> historyRecords,
        CancellationToken cancellationToken) =>
        throw new InvalidOperationException(
            "Organization first-run Outbox is not activated: its physical contract and WG-0 custody are not accepted.");
}
