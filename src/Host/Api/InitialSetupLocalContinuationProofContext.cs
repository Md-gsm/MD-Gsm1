using System;
using System.Threading;
using MDGsm.Setup.Contracts;

namespace MDGsm.Api;

/// <summary>
/// Scoped hand-off for the one-use local-continuation proof. The continuation
/// pipe worker sets it before invoking Platform orchestration; only the
/// Organization adapter may take it. It is never registered as a singleton
/// and never crosses an HTTP/client boundary.
/// </summary>
public sealed class InitialSetupLocalContinuationProofContext
{
    private InitialSetupLocalContinuationProof? _proof;

    public void Set(InitialSetupLocalContinuationProof proof)
    {
        ArgumentNullException.ThrowIfNull(proof);
        if (Interlocked.CompareExchange(ref _proof, proof, null) is not null)
            throw new InvalidOperationException("A local-continuation proof is already present in this setup scope.");
    }

    public InitialSetupLocalContinuationProof Take()
    {
        return Interlocked.Exchange(ref _proof, null)
            ?? throw new InvalidOperationException("The authenticated local-continuation proof is missing from this setup scope.");
    }
}
