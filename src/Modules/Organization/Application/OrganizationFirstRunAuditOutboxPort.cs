using System.Collections.Generic;
using System.Data.Common;
using System.Threading;
using System.Threading.Tasks;
using System.Data.Common;
using MDGsm.Organization.Domain;

namespace MDGsm.Organization.Application;

/// <summary>
/// App-level seam for atomically persisting the six first-run source audit intents.
/// The implementation must use the exact Organization transaction supplied by the caller.
/// </summary>
public interface IOrganizationFirstRunAuditOutbox
{
    Task EnqueueAsync(
        DbConnection connection,
        DbTransaction transaction,
        IReadOnlyList<OrganizationHistoryRecord> historyRecords,
        CancellationToken cancellationToken);
}
