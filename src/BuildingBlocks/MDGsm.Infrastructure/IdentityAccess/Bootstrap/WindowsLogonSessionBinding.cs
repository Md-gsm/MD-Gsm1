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
    /// Compares only the Windows logon identity and deliberately ignores
    /// ServiceInstanceId. This helper is not sufficient to authorize operation
    /// continuation; callers must also enforce IsExactContinuationOf.
    /// SID-only matching is insufficient: AuthenticationId/LUID and Terminal
    /// Services SessionId must also match.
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
