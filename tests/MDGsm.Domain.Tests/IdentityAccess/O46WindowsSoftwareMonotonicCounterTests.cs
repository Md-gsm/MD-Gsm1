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

        Assert.Throws<IOException>(() =>
            O46WindowsSoftwareMonotonicCounter.ProvisionNew(
                fixture.Root, InstallationId, policy));

        var reopened = new O46WindowsSoftwareMonotonicCounter(
            fixture.Root, InstallationId, policy);
        Assert.Equal(2UL, await reopened.ReadAsync(CancellationToken.None));
    }

    [Fact]
    public async Task Recovery_discards_only_an_exact_unpublished_next_candidate()
    {
        if (!OperatingSystem.IsWindows())
            return;

        using var targetFixture = new Fixture();
        using var sourceFixture = new Fixture();
        var targetPolicy = new TestDirectoryPolicy();
        var sourcePolicy = new TestDirectoryPolicy();

        O46WindowsSoftwareMonotonicCounter.ProvisionNew(
            targetFixture.Root, InstallationId, targetPolicy);
        O46WindowsSoftwareMonotonicCounter.ProvisionNew(
            sourceFixture.Root, InstallationId, sourcePolicy);

        var targetCounter = new O46WindowsSoftwareMonotonicCounter(
            targetFixture.Root, InstallationId, targetPolicy);
        var sourceCounter = new O46WindowsSoftwareMonotonicCounter(
            sourceFixture.Root, InstallationId, sourcePolicy);
        var targetNextPath = Path.Combine(targetFixture.Root, "software-counter.o46.next");
        var sourceCounterPath = Path.Combine(sourceFixture.Root, "software-counter.o46");

        // A crash after writing and flushing the candidate but before the
        // same-volume atomic rename leaves exactly current+1 in the .next file.
        await sourceCounter.IncrementOnceAsync(CancellationToken.None);
        File.Copy(sourceCounterPath, targetNextPath);
        Assert.Equal(0UL, await targetCounter.ReadAsync(CancellationToken.None));
        Assert.False(File.Exists(targetNextPath));

        // An authenticated candidate that skips a value is not a recoverable
        // interrupted write. Keep it as evidence and fail closed.
        await sourceCounter.IncrementOnceAsync(CancellationToken.None);
        File.Copy(sourceCounterPath, targetNextPath);
        await Assert.ThrowsAsync<InvalidDataException>(
            () => targetCounter.ReadAsync(CancellationToken.None));
        Assert.True(File.Exists(targetNextPath));
    }

    [Fact]
    public async Task Reopen_after_published_increment_with_lost_ack_observes_commit_without_incrementing_twice()
    {
        if (!OperatingSystem.IsWindows())
            return;

        using var publishedFixture = new Fixture();
        using var recoveryFixture = new Fixture();
        var publishedPolicy = new TestDirectoryPolicy();
        var recoveryPolicy = new TestDirectoryPolicy();

        O46WindowsSoftwareMonotonicCounter.ProvisionNew(
            publishedFixture.Root, InstallationId, publishedPolicy);
        O46WindowsSoftwareMonotonicCounter.ProvisionNew(
            recoveryFixture.Root, InstallationId, recoveryPolicy);

        var publishingProcess = new O46WindowsSoftwareMonotonicCounter(
            publishedFixture.Root, InstallationId, publishedPolicy);
        await publishingProcess.IncrementOnceAsync(CancellationToken.None);

        // Model the durable on-disk state after MoveFileEx committed the new
        // value but the caller lost its acknowledgement before observing it.
        // On restart, the new process must read that exact committed value and
        // continue at 2; it must never replay the already-published increment.
        var publishedBytes = await File.ReadAllBytesAsync(
            Path.Combine(publishedFixture.Root, "software-counter.o46"));
        try
        {
            await File.WriteAllBytesAsync(
                Path.Combine(recoveryFixture.Root, "software-counter.o46"),
                publishedBytes);
        }
        finally
        {
            System.Security.Cryptography.CryptographicOperations.ZeroMemory(publishedBytes);
        }

        var recoveredProcess = new O46WindowsSoftwareMonotonicCounter(
            recoveryFixture.Root, InstallationId, recoveryPolicy);
        Assert.Equal(1UL, await recoveredProcess.ReadAsync(CancellationToken.None));
        await recoveredProcess.IncrementOnceAsync(CancellationToken.None);
        Assert.Equal(2UL, await recoveredProcess.ReadAsync(CancellationToken.None));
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

        Assert.Throws<InvalidDataException>(() =>
            O46WindowsSoftwareMonotonicCounter.ProvisionNew(
                fixture.Root, InstallationId, policy));
    }

    private sealed class TestDirectoryPolicy : IO46JournalDirectoryPolicy
    {
        private string? _root;
        public bool RejectInheritedFiles { get; set; }

        public void ValidateRoot(string directory, Guid installationId)
        {
            Assert.Equal(InstallationId, installationId);
            Assert.True(Directory.Exists(directory));
            var fullPath = Path.GetFullPath(directory);
            if (_root is null) _root = fullPath;
            else Assert.Equal(_root, fullPath);
        }

        public void ValidateInheritedChild(string directory)
        {
            Assert.True(Directory.Exists(directory));
        }

        public void ValidateInheritedFile(string filePath)
        {
            if (RejectInheritedFiles)
                throw new UnauthorizedAccessException("Test policy rejected an inherited Journal file.");
            Assert.True(File.Exists(filePath));
            Assert.Equal(_root, Path.GetDirectoryName(Path.GetFullPath(filePath)));
            Assert.False((File.GetAttributes(filePath) & FileAttributes.ReparsePoint) != 0);
        }
    }

    [Fact]
    public void Counter_fails_closed_when_the_file_security_policy_cannot_validate_inherited_ACLs()
    {
        if (!OperatingSystem.IsWindows())
            return;

        using var fixture = new Fixture();
        var policy = new TestDirectoryPolicy();
        O46WindowsSoftwareMonotonicCounter.ProvisionNew(
            fixture.Root, InstallationId, policy);
        policy.RejectInheritedFiles = true;

        Assert.Throws<UnauthorizedAccessException>(() =>
            new O46WindowsSoftwareMonotonicCounter(
                fixture.Root, InstallationId, policy));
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
