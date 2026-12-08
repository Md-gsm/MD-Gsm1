using System;

namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

/// <summary>
/// Server-derived evidence for one live Windows logon session and one API-service
/// process lifetime. Values supplied by a pipe client are never accepted here.
/// </summary>
public readonly record struct WindowsLogonSessionBinding(
    string UserSid,
    ulong AuthenticationId,
    uint TerminalServicesSessionId,
    Guid ServiceInstanceId)
{
    public WindowsLogonSessionBinding Validate()
    {
        if (string.IsNullOrWhiteSpace(UserSid) ||
            AuthenticationId == 0 ||
            ServiceInstanceId == Guid.Empty)
        {
            throw new InvalidOperationException("The authenticated Windows logon-session binding is incomplete.");
        }

        return this;
    }

    /// <summary>
    /// Strict continuation within the same service process and Windows logon session.
    /// </summary>
    public bool IsExactContinuationOf(WindowsLogonSessionBinding original)
    {
        return IsSameWindowsLogonSession(original) &&
            ServiceInstanceId == original.ServiceInstanceId;
    }

    /// <summary>
    /// Allows an already-journaled operation to continue after the API service
    /// process restarts, but only when the server recaptures the exact same
    /// Windows logon session. SID-only matching is deliberately insufficient:
    /// AuthenticationId/LUID and Terminal Services SessionId must also match.
    /// ServiceInstanceId is expected to change across the restart and is checked
    /// separately against the current service process by the caller.
    /// </summary>
    public bool IsSameWindowsLogonSession(WindowsLogonSessionBinding other)
    {
        try
        {
            Validate();
            other.Validate();
        }
        catch (InvalidOperationException)
        {
            return false;
        }

        return string.Equals(UserSid, other.UserSid, StringComparison.Ordinal) &&
            AuthenticationId == other.AuthenticationId &&
            TerminalServicesSessionId == other.TerminalServicesSessionId;
    }
}
