using System.Security.Cryptography;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

public sealed class O46Tpm2NvMonotonicCounterTests
{
    private static readonly string ExpectedName =
        "000B" + Convert.ToHexString(Enumerable.Range(0, 32).Select(x => (byte)x).ToArray());

    private const uint CounterOwnerAttributes = 0x00000010u | 0x00000002u | 0x00020000u;
    private const uint CounterIndexAttributes = 0x00000010u | 0x00000004u | 0x00040000u;

    [Fact]
    public async Task Read_and_increment_use_the_same_pinned_existing_index()
    {
        var binding = new O46TpmNvCounterBinding(
            0x000123, ExpectedName, CounterOwnerAttributes,
            O46TpmNvAuthorizationMode.OwnerHierarchy);
        var factory = new FakeSessionFactory(42);
        var counter = new O46Tpm2NvMonotonicCounter(binding, 40UL, factory);

        Assert.Equal(2UL, await counter.ReadAsync(CancellationToken.None));
        await counter.IncrementOnceAsync(CancellationToken.None);

        Assert.Equal(2, factory.OpenCount);
        Assert.Equal(new[] { 0x000123u, 0x000123u }, factory.OpenedIndexes);
        Assert.Equal(1, factory.IncrementCount);
        Assert.Equal(2, factory.DisposeCount);
    }

    [Fact]
    public async Task Uninitialized_or_unauthorized_counter_errors_are_never_converted_to_zero()
    {
        var factory = new FakeSessionFactory(
            new InvalidOperationException("TPM_RC_NV_UNINITIALIZED"));
        var counter = new O46Tpm2NvMonotonicCounter(
            new O46TpmNvCounterBinding(0x000123, ExpectedName, CounterOwnerAttributes,
                O46TpmNvAuthorizationMode.OwnerHierarchy),
            1UL,
            factory);

        var error = await Assert.ThrowsAsync<InvalidOperationException>(
            () => counter.ReadAsync(CancellationToken.None));

        Assert.Contains("TPM_RC_NV_UNINITIALIZED", error.Message);
        Assert.Equal(0, factory.IncrementCount);
        Assert.Equal(1, factory.DisposeCount);
    }

    [Fact]
    public async Task Increment_error_is_not_retried_by_the_adapter()
    {
        var factory = new FakeSessionFactory(
            readValue: 5,
            incrementError: new IOException("TPM response lost"));
        var counter = new O46Tpm2NvMonotonicCounter(
            new O46TpmNvCounterBinding(0x000123, ExpectedName, CounterOwnerAttributes,
                O46TpmNvAuthorizationMode.OwnerHierarchy),
            1UL,
            factory);

        await Assert.ThrowsAsync<IOException>(() => counter.IncrementOnceAsync(CancellationToken.None));

        Assert.Equal(1, factory.IncrementCount);
        Assert.Equal(1, factory.OpenCount);
        Assert.Equal(1, factory.DisposeCount);
    }

    [Fact]
    public async Task Counter_below_immutable_baseline_is_reported_as_rollback_not_wrapped_or_zero()
    {
        var factory = new FakeSessionFactory(99);
        var counter = new O46Tpm2NvMonotonicCounter(
            new O46TpmNvCounterBinding(0x000123, ExpectedName, CounterOwnerAttributes,
                O46TpmNvAuthorizationMode.OwnerHierarchy),
            100UL,
            factory);

        await Assert.ThrowsAsync<CryptographicException>(
            () => counter.ReadAsync(CancellationToken.None));

        Assert.Equal(1, factory.OpenCount);
        Assert.Equal(1, factory.DisposeCount);
    }

    [Fact]
    public void Zero_baseline_is_rejected_when_constructing_runtime_counter()
    {
        var factory = new FakeSessionFactory(42);
        Assert.Throws<ArgumentOutOfRangeException>(() =>
            new O46Tpm2NvMonotonicCounter(
                new O46TpmNvCounterBinding(0x000123, ExpectedName, CounterOwnerAttributes,
                    O46TpmNvAuthorizationMode.OwnerHierarchy),
                0UL,
                factory));
    }

    [Fact]
    public async Task Cancellation_before_dispatch_does_not_open_a_TPM_session()
    {
        using var cts = new CancellationTokenSource();
        cts.Cancel();
        var factory = new FakeSessionFactory(0);
        var counter = new O46Tpm2NvMonotonicCounter(
            new O46TpmNvCounterBinding(0x000123, ExpectedName, CounterOwnerAttributes,
                O46TpmNvAuthorizationMode.OwnerHierarchy),
            1UL,
            factory);

        await Assert.ThrowsAnyAsync<OperationCanceledException>(
            () => counter.IncrementOnceAsync(cts.Token));

        Assert.Equal(0, factory.OpenCount);
    }

    [Fact]
    public void Binding_requires_a_real_sha256_name_counter_and_matching_auth_mode()
    {
        Assert.Throws<ArgumentException>(() => new O46TpmNvCounterBinding(
            0x000123, "0004" + new string('A', 64), CounterOwnerAttributes,
            O46TpmNvAuthorizationMode.OwnerHierarchy).Validate());

        Assert.Throws<ArgumentException>(() => new O46TpmNvCounterBinding(
            0x000123, ExpectedName, 0x00000002u | 0x00020000u,
            O46TpmNvAuthorizationMode.OwnerHierarchy).Validate());

        Assert.Throws<ArgumentException>(() => new O46TpmNvCounterBinding(
            0x000123, ExpectedName, CounterIndexAttributes,
            O46TpmNvAuthorizationMode.OwnerHierarchy).Validate());

        Assert.Throws<ArgumentOutOfRangeException>(() => new O46TpmNvCounterBinding(
            0, ExpectedName, CounterOwnerAttributes,
            O46TpmNvAuthorizationMode.OwnerHierarchy).Validate());
    }

    [Fact]
    public void Binding_accepts_index_auth_only_when_explicitly_configured()
    {
        var binding = new O46TpmNvCounterBinding(
            0x000123, ExpectedName, CounterIndexAttributes,
            O46TpmNvAuthorizationMode.NvIndexAuthValue).Validate();

        Assert.Equal(0x000123u, binding.NvIndex);
    }

    private sealed class FakeSessionFactory : IO46TpmNvCounterSessionFactory
    {
        private readonly ulong _readValue;
        private readonly Exception? _readError;
        private readonly Exception? _incrementError;

        public int OpenCount { get; private set; }
        public int IncrementCount { get; private set; }
        public int DisposeCount { get; private set; }
        public List<uint> OpenedIndexes { get; } = [];

        public FakeSessionFactory(ulong readValue, Exception? incrementError = null)
        {
            _readValue = readValue;
            _incrementError = incrementError;
        }

        public FakeSessionFactory(Exception readError)
        {
            _readError = readError;
        }

        public IO46TpmNvCounterSession Open(O46TpmNvCounterBinding binding)
        {
            OpenCount++;
            OpenedIndexes.Add(binding.NvIndex);
            return new FakeSession(this);
        }

        private sealed class FakeSession(FakeSessionFactory owner) : IO46TpmNvCounterSession
        {
            public ulong ReadCounter()
            {
                if (owner._readError is not null)
                    throw owner._readError;
                return owner._readValue;
            }

            public void IncrementOnce()
            {
                owner.IncrementCount++;
                if (owner._incrementError is not null)
                    throw owner._incrementError;
            }

            public void Dispose() => owner.DisposeCount++;
        }
    }
}
