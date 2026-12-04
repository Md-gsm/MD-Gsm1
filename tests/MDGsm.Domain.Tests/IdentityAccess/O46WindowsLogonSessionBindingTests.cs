using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

public sealed class O46WindowsLogonSessionBindingTests
{
    private static readonly Guid ServiceInstance = Guid.Parse("7d0f96c6-1b1d-4c8f-a5ab-1db5d2f15a90");

    [Fact]
    public void Every_identity_wrapper_in_the_same_process_observes_one_process_wide_identifier()
    {
        var firstConsumer = new O46ServiceProcessIdentity();
        var secondConsumer = new O46ServiceProcessIdentity();

        Assert.NotEqual(Guid.Empty, firstConsumer.ServiceInstanceId);
        Assert.Equal(firstConsumer.ServiceInstanceId, secondConsumer.ServiceInstanceId);
    }

    [Fact]
    public void Exact_same_logon_session_and_service_instance_is_the_only_continuation()
    {
        var original = new WindowsLogonSessionBinding("S-1-5-21-100-200-300-1001",
            0x0000000100000042, 3, ServiceInstance);

        Assert.True(original.IsExactContinuationOf(original));
    }

    [Fact]
    public void Same_sid_with_a_different_authentication_luid_is_denied()
    {
        var original = new WindowsLogonSessionBinding("S-1-5-21-100-200-300-1001",
            0x0000000100000042, 3, ServiceInstance);
        var secondLogon = original with { AuthenticationId = 0x0000000100000043 };

        Assert.False(secondLogon.IsExactContinuationOf(original));
    }

    [Fact]
    public void Same_logon_luid_with_a_different_terminal_services_session_is_denied()
    {
        var original = new WindowsLogonSessionBinding("S-1-5-21-100-200-300-1001",
            0x0000000100000042, 3, ServiceInstance);
        var secondSession = original with { TerminalServicesSessionId = 4 };

        Assert.False(secondSession.IsExactContinuationOf(original));
    }

    [Fact]
    public void Service_restart_changes_the_binding_and_blocks_automatic_continuation()
    {
        var original = new WindowsLogonSessionBinding("S-1-5-21-100-200-300-1001",
            0x0000000100000042, 3, ServiceInstance);
        var restartedService = original with { ServiceInstanceId = Guid.NewGuid() };

        Assert.False(restartedService.IsExactContinuationOf(original));
    }

    [Fact]
    public void Same_windows_logon_session_may_continue_after_service_restart_but_not_across_logon_sessions()
    {
        var original = new WindowsLogonSessionBinding("S-1-5-21-100-200-300-1001",
            0x0000000100000042, 3, ServiceInstance);
        var restartedService = original with { ServiceInstanceId = Guid.NewGuid() };

        Assert.False(restartedService.IsExactContinuationOf(original));
        Assert.True(restartedService.IsSameWindowsLogonSession(original));

        var differentLogon = restartedService with { AuthenticationId = original.AuthenticationId + 1 };
        Assert.False(differentLogon.IsSameWindowsLogonSession(original));

        var differentTerminalSession = restartedService with { TerminalServicesSessionId = original.TerminalServicesSessionId + 1 };
        Assert.False(differentTerminalSession.IsSameWindowsLogonSession(original));
    }

    [Fact]
    public void Incomplete_or_uninitialized_binding_is_rejected()
    {
        Assert.Throws<InvalidOperationException>(() =>
            new WindowsLogonSessionBinding("", 0, 0, Guid.Empty).Validate());
    }

    [Fact]
    public void Incomplete_bindings_never_match_even_themselves()
    {
        var incomplete = default(WindowsLogonSessionBinding);
        var valid = new WindowsLogonSessionBinding("S-1-5-21-100-200-300-1001",
            0x0000000100000042, 3, ServiceInstance);

        Assert.False(incomplete.IsExactContinuationOf(incomplete));
        Assert.False(valid.IsExactContinuationOf(incomplete));
        Assert.False(incomplete.IsExactContinuationOf(valid));
    }
}
