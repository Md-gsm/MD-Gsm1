using System.Threading;
using System.Threading.Tasks;

namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

/// <summary>
/// The two fixed database operations used by the local initial-owner workflow.
/// This port exposes no general SQL, table access, or account mutation method.
/// </summary>
public interface IO46OwnerBootstrapRoutinePort
{
    Task<O46IssueChallengeResult> IssueAsync(
        O46IssueChallengeRequest request,
        CancellationToken cancellationToken = default);

    Task<O46ClaimOwnerResult> ClaimAsync(
        O46ClaimOwnerRequest request,
        CancellationToken cancellationToken = default);
}
