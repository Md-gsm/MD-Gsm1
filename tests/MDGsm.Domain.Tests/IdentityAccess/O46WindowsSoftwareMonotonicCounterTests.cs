using System.Runtime.Versioning;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

[SupportedOSPlatform("windows")]
public sealed class O46WindowsSoftwareMonotonicCounterTests
{
    private static readonly Guid InstallationId =
        Guid.Parse("632c46e0-0d63-4b13-8765-44bc20c7e0a1");

    [Fact]
    public async Task Provisioning_creates_zero_once_and_repair_never_resets_the_value()
    {
        if (!OperatingSystem.IsWindows())
            return;

        using var fixture = new Fixture();
        var policy = new TestDirectoryPolicy();

        Assert.Throws<FileNotFoundException>(() =>
            new O46WindowsSoftwareMonotonicCounter(
                fixture.Root, InstallationId, policy));

        O46WindowsSoftwareMonotonicCounter.ProvisionNew(
            fixture.Root, InstallationId, policy);
        // An exact repeat of the initial Setup stage is accepted only while
        // the authenticated counter remains at its original zero baseline.
        O46WindowsSoftwareMonotonicCounter.ProvisionNew(
            fixture.Root, InstallationId, policy);

        var counter = new O46WindowsSoftwareMonotonicCounter(
            fixture.Root, InstallationId, policy);
        Assert.Equal(0UL, await counter.ReadAsync(CancellationToken.None));
        Assert.Equal(
            O46CounterAssuranceProfile.SoftwareProtectedRollbackable,
            counter.AssuranceProfile);

        await counter.IncrementOnceAsync(CancellationToken.None);
        await counter.IncrementOnceAsync(CancellationToken.None);

        Assert.Throws<InvalidDataException>(() =>
            O46WindowsSoftwareMonotonicCounter.ProvisionNew(
                fixture.Root, InstallationId, policy));

        var reopened = new O46WindowsSoftwareMonotonicCounter(
            fixture.Root, InstallationId, policy);
        Assert.Equal(2UL, await reopened.ReadAsync(CancellationToken.None));
    }

    [Fact]
    public async Task Concurrent_increments_are_serialized_and_published_once_each()
    {
        if (!OperatingSystem.IsWindows())
            return;

        using var fixture = new Fixture();
        var policy = new TestDirectoryPolicy();
        O46WindowsSoftwareMonotonicCounter.ProvisionNew(
            fixture.Root, InstallationId, policy);
        var counter = new O46WindowsSoftwareMonotonicCounter(
            fixture.Root, InstallationId, policy);

        var increments = Enumerable.Range(0, 8)
            .Select(_ => counter.IncrementOnceAsync(CancellationToken.None));

        await Task.WhenAll(increments);

        Assert.Equal(8UL, await counter.ReadAsync(CancellationToken.None));
    }

    [Fact]
    public async Task Counter_rejects_corruption_instead_of_recreating_a_zero_baseline()
    {
        if (!OperatingSystem.IsWindows())
            return;

        using var fixture = new Fixture();
        var policy = new TestDirectoryPolicy();
        O46WindowsSoftwareMonotonicCounter.ProvisionNew(
            fixture.Root, InstallationId, policy);

        var counterPath = Path.Combine(fixture.Root, "software-counter.o46");
        File.WriteAllBytes(counterPath, [0x01, 0x02, 0x03]);

        var counter = new O46WindowsSoftwareMonotonicCounter(
            fixture.Root, InstallationId, policy);
        await Assert.ThrowsAsync<InvalidDataException>(
            () => counter.ReadAsync(CancellationToken.None));

        Assert.Throws<IOException>(() =>
            O46WindowsSoftwareMonotonicCounter.ProvisionNew(
                fixture.Root, InstallationId, policy));
    }

    private sealed class TestDirectoryPolicy : IO46JournalDirectoryPolicy
    {
        public void ValidateRoot(string directory, Guid installationId)
        {
            Assert.Equal(InstallationId, installationId);
            Assert.True(Directory.Exists(directory));
        }

        public void ValidateInheritedChild(string directory)
        {
            Assert.True(Directory.Exists(directory));
        }
    }

    private sealed class Fixture : IDisposable
    {
        public Fixture()
        {
            Root = Path.Combine(
                Path.GetTempPath(),
                "MDGsm-O46-SoftwareCounter-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(Root);
        }

        public string Root { get; }

        public void Dispose()
        {
            if (Directory.Exists(Root))
                Directory.Delete(Root, recursive: true);
        }
    }
}
