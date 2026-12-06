using System.Security.Cryptography;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

public sealed class O46TpmProvisioningCoordinatorTests
{
    private const uint NvAttributes =
        0x00000010u | 0x00000004u | 0x00040000u | 0x02000000u;

    private static O46TpmNvCounterBinding CreateBinding()
    {
        var name = new byte[O46TpmPersistentObjectMetadata.TpmSha256NameLength];
        name[0] = 0x00;
        name[1] = 0x0B;
        RandomNumberGenerator.Fill(name.AsSpan(2));
        try
        {
            return new O46TpmNvCounterBinding(
                0x00004620,
                Convert.ToHexString(name),
                NvAttributes,
                O46TpmNvAuthorizationMode.NvIndexAuthValue);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(name);
        }
    }

    private static byte[] CreateName(byte seed)
    {
        var name = new byte[O46TpmPersistentObjectMetadata.TpmSha256NameLength];
        name[0] = 0x00;
        name[1] = 0x0B;
        for (var i = 2; i < name.Length; i++)
            name[i] = unchecked((byte)(seed + i));
        return name;
    }

    [Fact]
    public void Coordinator_completes_exact_one_time_TPM_provisioning_and_retires_only_committed_intent()
    {
        var installationId = Guid.CreateVersion7();
        var binding = CreateBinding();
        var sessionFactory = new FakeSessionFactory();
        var intentStore = new InMemoryIntentStore(installationId, binding);
        var metadataProvisioner = new FakeRuntimeMetadataProvisioner(installationId, binding);
        var coordinator = new O46TpmProvisioningCoordinator(
            installationId, binding, intentStore, sessionFactory, metadataProvisioner);

        coordinator.RunToCompletion();

        Assert.Equal(1, sessionFactory.OpenCount);
        Assert.Equal(1, sessionFactory.State.SigningPersistCount);
        Assert.Equal(1, sessionFactory.State.WrappingPersistCount);
        Assert.Equal(2, sessionFactory.State.SigningAuthorizationVerifyCount);
        Assert.Equal(2, sessionFactory.State.WrappingAuthorizationVerifyCount);
        Assert.Equal(3, sessionFactory.State.SigningEnsureCalls);
        Assert.Equal(2, sessionFactory.State.WrappingEnsureCalls);
        Assert.Equal(1, sessionFactory.State.NvDefineCount);
        Assert.Equal(1, sessionFactory.State.NvIncrementCount);
        Assert.Equal(2, metadataProvisioner.PublishCount);
        Assert.True(metadataProvisioner.LastDecodedMetadata);
        Assert.Equal(0x0000000000000065UL, metadataProvisioner.LastBaseline);
        Assert.True(intentStore.WasRetired);
        Assert.Null(intentStore.TryLoad(binding));
    }

    [Fact]
    public void Coordinator_recovers_when_signing_EvictControl_committed_but_acknowledgement_was_lost()
    {
        var installationId = Guid.CreateVersion7();
        var binding = CreateBinding();
        var sessionFactory = new FakeSessionFactory
        {
            State = new FakeTpmState { LoseFirstSigningPersistAcknowledgement = true }
        };
        var intentStore = new InMemoryIntentStore(installationId, binding);
        var metadataProvisioner = new FakeRuntimeMetadataProvisioner(installationId, binding);
        var coordinator = new O46TpmProvisioningCoordinator(
            installationId, binding, intentStore, sessionFactory, metadataProvisioner);

        Assert.Throws<IOException>(() => coordinator.RunToCompletion());
        using (var afterUnknown = intentStore.TryLoad(binding))
        {
            Assert.NotNull(afterUnknown);
            Assert.Equal(O46TpmProvisioningStage.ObjectsPrepared, afterUnknown!.Stage);
        }

        coordinator.RunToCompletion();

        Assert.Equal(2, sessionFactory.OpenCount);
        Assert.Equal(1, sessionFactory.State.SigningPersistCount);
        Assert.Equal(1, sessionFactory.State.WrappingPersistCount);
        Assert.Equal(4, sessionFactory.State.SigningEnsureCalls);
        Assert.Equal(2, sessionFactory.State.WrappingEnsureCalls);
        Assert.Equal(1, sessionFactory.State.NvDefineCount);
        Assert.Equal(1, sessionFactory.State.NvIncrementCount);
        Assert.Equal(2, sessionFactory.State.SigningAuthorizationVerifyCount);
        Assert.Equal(2, sessionFactory.State.WrappingAuthorizationVerifyCount);
        Assert.Equal(2, metadataProvisioner.PublishCount);
        Assert.True(intentStore.WasRetired);
    }

    [Fact]
    public void Coordinator_retries_ambiguous_pre_genesis_NV_increment_and_commits_the_new_actual_baseline()
    {
        var installationId = Guid.CreateVersion7();
        var binding = CreateBinding();
        var sessionFactory = new FakeSessionFactory
        {
            State = new FakeTpmState { LoseFirstNvIncrementAcknowledgement = true }
        };
        var intentStore = new InMemoryIntentStore(installationId, binding);
        var metadataProvisioner = new FakeRuntimeMetadataProvisioner(installationId, binding);
        var coordinator = new O46TpmProvisioningCoordinator(
            installationId, binding, intentStore, sessionFactory, metadataProvisioner);

        Assert.Throws<IOException>(() => coordinator.RunToCompletion());
        using (var afterUnknown = intentStore.TryLoad(binding))
        {
            Assert.NotNull(afterUnknown);
            Assert.Equal(O46TpmProvisioningStage.WrappingObjectPersisted, afterUnknown!.Stage);
            Assert.Equal(0UL, afterUnknown.NvCounterBaseline);
        }

        coordinator.RunToCompletion();

        Assert.Equal(2, sessionFactory.OpenCount);
        Assert.Equal(2, sessionFactory.State.NvIncrementCount);
        Assert.Equal(1, sessionFactory.State.NvDefineCount);
        Assert.Equal(4, sessionFactory.State.SigningEnsureCalls);
        Assert.Equal(3, sessionFactory.State.WrappingEnsureCalls);
        Assert.Equal(2, sessionFactory.State.SigningAuthorizationVerifyCount);
        Assert.Equal(2, sessionFactory.State.WrappingAuthorizationVerifyCount);
        Assert.Equal(0x0000000000000066UL, metadataProvisioner.LastBaseline);
        Assert.True(metadataProvisioner.LastDecodedMetadata);
        Assert.True(intentStore.WasRetired);
    }

    [Fact]
    public void Coordinator_keeps_terminal_intent_when_durable_installer_marker_callback_fails()
    {
        var installationId = Guid.CreateVersion7();
        var binding = CreateBinding();
        var sessionFactory = new FakeSessionFactory();
        var intentStore = new InMemoryIntentStore(installationId, binding);
        var metadataProvisioner = new FakeRuntimeMetadataProvisioner(installationId, binding);
        var coordinator = new O46TpmProvisioningCoordinator(
            installationId, binding, intentStore, sessionFactory, metadataProvisioner);

        Assert.Throws<IOException>(() =>
            coordinator.RunToCompletion(() =>
                throw new IOException("Simulated registry flush failure before Intent retirement.")));

        using (var pending = intentStore.TryLoad(binding))
        {
            Assert.NotNull(pending);
            Assert.Equal(O46TpmProvisioningStage.MetadataCommitted, pending!.Stage);
        }
        Assert.False(intentStore.WasRetired);

        var markerWrites = 0;
        coordinator.RunToCompletion(() => markerWrites++);

        Assert.Equal(1, markerWrites);
        Assert.Equal(3, sessionFactory.State.SigningEnsureCalls);
        Assert.Equal(2, sessionFactory.State.WrappingEnsureCalls);
        Assert.Equal(3, sessionFactory.State.SigningAuthorizationVerifyCount);
        Assert.Equal(3, sessionFactory.State.WrappingAuthorizationVerifyCount);
        Assert.Equal(1, sessionFactory.State.NvIncrementCount);
        Assert.True(intentStore.WasRetired);
    }

    private sealed class InMemoryIntentStore(
        Guid installationId,
        O46TpmNvCounterBinding binding) : IO46TpmProvisioningIntentStore
    {
        private O46TpmProvisioningIntent? _current;
        public bool WasRetired { get; private set; }

        public O46TpmProvisioningIntent? TryLoad(O46TpmNvCounterBinding requestedBinding)
        {
            requestedBinding.Validate();
            return _current is null ? null : Clone(_current);
        }

        public void Create(O46TpmProvisioningIntent intent, O46TpmNvCounterBinding requestedBinding)
        {
            if (_current is not null)
                throw new IOException("An O-46 Intent already exists.");
            intent.Validate(requestedBinding, installationId);
            _current = Clone(intent);
        }

        public void Advance(
            O46TpmProvisioningIntent current,
            O46TpmProvisioningIntent next,
            O46TpmNvCounterBinding requestedBinding)
        {
            current.Validate(requestedBinding, installationId);
            next.Validate(requestedBinding, installationId);
            if (_current is null)
                throw new FileNotFoundException("No O-46 Intent exists.");

            var actual = _current.Encode();
            var expected = current.Encode();
            try
            {
                if (!CryptographicOperations.FixedTimeEquals(actual, expected))
                    throw new CryptographicException("The caller's current O-46 Intent differs from the durable state.");
            }
            finally
            {
                CryptographicOperations.ZeroMemory(actual);
                CryptographicOperations.ZeroMemory(expected);
            }

            if ((byte)next.Stage != (byte)current.Stage + 1)
                throw new InvalidOperationException("O-46 Intent stage regression or jump.");

            var replacement = Clone(next);
            _current.Dispose();
            _current = replacement;
        }

        public void Retire(Guid provisioningId, O46TpmNvCounterBinding requestedBinding)
        {
            if (_current is null ||
                _current.ProvisioningId != provisioningId ||
                _current.Stage != O46TpmProvisioningStage.MetadataCommitted)
                throw new InvalidOperationException("Only the exact MetadataCommitted Intent can be retired.");

            _current.Dispose();
            _current = null;
            WasRetired = true;
        }

        private O46TpmProvisioningIntent Clone(O46TpmProvisioningIntent value)
        {
            var encoded = value.Encode();
            try { return O46TpmProvisioningIntent.Decode(encoded, installationId, binding); }
            finally { CryptographicOperations.ZeroMemory(encoded); }
        }
    }

    private sealed class FakeRuntimeMetadataProvisioner(
        Guid installationId,
        O46TpmNvCounterBinding binding) : IO46TpmRuntimeMetadataProvisioner
    {
        public int PublishCount { get; private set; }
        public bool LastDecodedMetadata { get; private set; }
        public ulong LastBaseline { get; private set; }

        public void EnsureMetadata(Guid requestedInstallationId, ReadOnlySpan<byte> expectedPlaintext)
        {
            Assert.Equal(installationId, requestedInstallationId);
            using var metadata = O46TpmPersistentObjectMetadata.Decode(
                expectedPlaintext, installationId, binding);
            LastDecodedMetadata = true;
            LastBaseline = metadata.NvCounterBaseline;
            PublishCount++;
        }
    }

    private sealed class FakeTpmState
    {
        public byte[] SigningName { get; } = CreateName(0x31);
        public byte[] WrappingName { get; } = CreateName(0x71);
        public byte[] NvName { get; set; } = [];
        public bool SigningPersisted { get; set; }
        public bool WrappingPersisted { get; set; }
        public bool NvDefined { get; set; }
        public bool LoseFirstSigningPersistAcknowledgement { get; set; }
        public bool LoseFirstNvIncrementAcknowledgement { get; set; }
        public int SigningPersistCount { get; set; }
        public int WrappingPersistCount { get; set; }
        public int SigningAuthorizationVerifyCount { get; set; }
        public int WrappingAuthorizationVerifyCount { get; set; }
        public byte[]? SigningAuthorizationDigest { get; set; }
        public byte[]? WrappingAuthorizationDigest { get; set; }
        public int SigningEnsureCalls { get; set; }
        public int WrappingEnsureCalls { get; set; }
        public int NvDefineCount { get; set; }
        public int NvIncrementCount { get; set; }
        public ulong RawCounter { get; set; } = 0x0000000000000064UL;
    }

    private sealed class FakeSessionFactory : IO46TpmProvisioningSessionFactory
    {
        public FakeTpmState State { get; init; } = new();
        public int OpenCount { get; private set; }

        public IO46TpmProvisioningSession Open()
        {
            OpenCount++;
            return new FakeProvisioningSession(State);
        }
    }

    private sealed class FakeProvisioningSession(FakeTpmState state) : IO46TpmProvisioningSession
    {
        public byte[] CreateSigningObjectName(ReadOnlySpan<byte> signingAuthValue)
        {
            Assert.Equal(O46TpmPersistentObjectMetadata.AuthValueLength, signingAuthValue.Length);
            return state.SigningName.ToArray();
        }

        public byte[] CreateWrappingObjectName(ReadOnlySpan<byte> wrappingAuthValue)
        {
            Assert.Equal(O46TpmPersistentObjectMetadata.AuthValueLength, wrappingAuthValue.Length);
            return state.WrappingName.ToArray();
        }

        public byte[]? ReadPersistentObjectName(uint persistentHandle)
        {
            if (persistentHandle == O46TpmPersistentObjectMetadata.SigningPersistentHandle)
                return state.SigningPersisted ? state.SigningName.ToArray() : null;
            if (persistentHandle == O46TpmPersistentObjectMetadata.WrappingPersistentHandle)
                return state.WrappingPersisted ? state.WrappingName.ToArray() : null;
            throw new UnauthorizedAccessException("Unexpected O-46 persistent handle.");
        }

        public void EnsurePersistentSigningObject(
            ReadOnlySpan<byte> signingAuthValue,
            ReadOnlySpan<byte> expectedName)
        {
            state.SigningEnsureCalls++;
            Assert.Equal(O46TpmPersistentObjectMetadata.AuthValueLength, signingAuthValue.Length);
            Assert.Equal(state.SigningName, expectedName.ToArray());
            var authorizationDigest = SHA256.HashData(signingAuthValue);
            try
            {
                if (!state.SigningPersisted)
                {
                    state.SigningPersisted = true;
                    state.SigningPersistCount++;
                    state.SigningAuthorizationDigest = authorizationDigest.ToArray();
                }
                else
                {
                    Assert.NotNull(state.SigningAuthorizationDigest);
                    Assert.True(CryptographicOperations.FixedTimeEquals(
                        authorizationDigest, state.SigningAuthorizationDigest));
                }
            }
            finally
            {
                CryptographicOperations.ZeroMemory(authorizationDigest);
            }

            if (state.LoseFirstSigningPersistAcknowledgement)
            {
                state.LoseFirstSigningPersistAcknowledgement = false;
                throw new IOException("Simulated lost TPM EvictControl acknowledgement after commit.");
            }
        }

        public void EnsurePersistentWrappingObject(
            ReadOnlySpan<byte> wrappingAuthValue,
            ReadOnlySpan<byte> expectedName)
        {
            state.WrappingEnsureCalls++;
            Assert.Equal(O46TpmPersistentObjectMetadata.AuthValueLength, wrappingAuthValue.Length);
            Assert.Equal(state.WrappingName, expectedName.ToArray());
            var authorizationDigest = SHA256.HashData(wrappingAuthValue);
            try
            {
                if (!state.WrappingPersisted)
                {
                    state.WrappingPersisted = true;
                    state.WrappingPersistCount++;
                    state.WrappingAuthorizationDigest = authorizationDigest.ToArray();
                }
                else
                {
                    Assert.NotNull(state.WrappingAuthorizationDigest);
                    Assert.True(CryptographicOperations.FixedTimeEquals(
                        authorizationDigest, state.WrappingAuthorizationDigest));
                }
            }
            finally
            {
                CryptographicOperations.ZeroMemory(authorizationDigest);
            }
        }

        public void VerifySigningAuthorization(ReadOnlySpan<byte> signingAuthValue)
        {
            Assert.Equal(O46TpmPersistentObjectMetadata.AuthValueLength, signingAuthValue.Length);
            Assert.True(state.SigningPersisted, "The signing AuthValue cannot be verified before persistence.");
            var digest = SHA256.HashData(signingAuthValue);
            try
            {
                Assert.NotNull(state.SigningAuthorizationDigest);
                Assert.True(CryptographicOperations.FixedTimeEquals(digest, state.SigningAuthorizationDigest));
                state.SigningAuthorizationVerifyCount++;
            }
            finally
            {
                CryptographicOperations.ZeroMemory(digest);
            }
        }

        public void VerifyWrappingAuthorization(ReadOnlySpan<byte> wrappingAuthValue)
        {
            Assert.Equal(O46TpmPersistentObjectMetadata.AuthValueLength, wrappingAuthValue.Length);
            Assert.True(state.WrappingPersisted, "The wrapping AuthValue cannot be verified before persistence.");
            var digest = SHA256.HashData(wrappingAuthValue);
            try
            {
                Assert.NotNull(state.WrappingAuthorizationDigest);
                Assert.True(CryptographicOperations.FixedTimeEquals(digest, state.WrappingAuthorizationDigest));
                state.WrappingAuthorizationVerifyCount++;
            }
            finally
            {
                CryptographicOperations.ZeroMemory(digest);
            }
        }

        public byte[]? ReadNvCounterName(O46TpmNvCounterBinding requestedBinding)
        {
            requestedBinding.Validate();
            return state.NvDefined ? state.NvName.ToArray() : null;
        }

        public void EnsureNvCounterExists(
            O46TpmNvCounterBinding requestedBinding,
            ReadOnlySpan<byte> nvAuthValue)
        {
            requestedBinding.Validate();
            Assert.Equal(O46TpmPersistentObjectMetadata.AuthValueLength, nvAuthValue.Length);
            if (state.NvDefined)
                return;

            state.NvDefined = true;
            state.NvDefineCount++;
            state.NvName = requestedBinding.DecodeExpectedName();
        }

        public ulong IncrementAndReadNvCounter(
            O46TpmNvCounterBinding requestedBinding,
            ReadOnlySpan<byte> nvAuthValue)
        {
            EnsureNvCounterExists(requestedBinding, nvAuthValue);
            state.RawCounter++;
            state.NvIncrementCount++;
            if (state.LoseFirstNvIncrementAcknowledgement)
            {
                state.LoseFirstNvIncrementAcknowledgement = false;
                throw new IOException("Simulated lost TPM NV_Increment acknowledgement after commit.");
            }
            return state.RawCounter;
        }

        public ulong ReadNvCounter(
            O46TpmNvCounterBinding requestedBinding,
            ReadOnlySpan<byte> nvAuthValue)
        {
            requestedBinding.Validate();
            if (!state.NvDefined)
                throw new InvalidOperationException("NV counter has not been defined.");
            return state.RawCounter;
        }

        public void Dispose()
        {
            // TPM persistent state is intentionally retained across sessions.
        }
    }
}
