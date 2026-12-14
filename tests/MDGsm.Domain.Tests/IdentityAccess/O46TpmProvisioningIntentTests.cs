using System.Security.Cryptography;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

public sealed class O46TpmProvisioningIntentTests
{
    private const uint NvAttributes =
        0x00000010u | // TPMA_NV_COUNTER
        0x00000004u | // TPMA_NV_AUTHWRITE
        0x00040000u | // TPMA_NV_AUTHREAD
        0x02000000u;  // TPMA_NV_NO_DA

    private static O46TpmNvCounterBinding CreateBinding(uint index = 0x00004620)
    {
        var name = NewName();
        try
        {
            return new O46TpmNvCounterBinding(
                index,
                Convert.ToHexString(name),
                NvAttributes,
                O46TpmNvAuthorizationMode.NvIndexAuthValue);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(name);
        }
    }

    private static byte[] NewName()
    {
        var name = new byte[O46TpmPersistentObjectMetadata.TpmSha256NameLength];
        name[0] = 0x00;
        name[1] = 0x0B;
        RandomNumberGenerator.Fill(name.AsSpan(2));
        return name;
    }

    [Fact]
    public void Intent_roundtrips_all_monotonic_stages_with_names_committed_before_persistence()
    {
        var installationId = Guid.CreateVersion7();
        var binding = CreateBinding();
        var signingName = NewName();
        var wrappingName = NewName();
        var nvName = binding.DecodeExpectedName();

        try
        {
            using var prepared = O46TpmProvisioningIntent.Create(installationId, binding);
            Assert.Equal(O46TpmProvisioningStage.Prepared, prepared.Stage);

            var preparedBytes = prepared.Encode();
            try
            {
                using var decodedPrepared = O46TpmProvisioningIntent.Decode(
                    preparedBytes, installationId, binding);
                Assert.Equal(prepared.ProvisioningId, decodedPrepared.ProvisioningId);
                Assert.Equal(O46TpmProvisioningStage.Prepared, decodedPrepared.Stage);
            }
            finally
            {
                CryptographicOperations.ZeroMemory(preparedBytes);
            }

            using var objectsPrepared = prepared.BindTransientObjectNames(
                binding, signingName, wrappingName);
            Assert.Equal(O46TpmProvisioningStage.ObjectsPrepared, objectsPrepared.Stage);
            Assert.Equal(signingName, objectsPrepared.CopySigningName());
            Assert.Equal(wrappingName, objectsPrepared.CopyWrappingName());

            using var signingPersisted = objectsPrepared.Advance(
                O46TpmProvisioningStage.SigningObjectPersisted, binding);
            using var wrappingPersisted = signingPersisted.Advance(
                O46TpmProvisioningStage.WrappingObjectPersisted, binding);
            const ulong rawCounterBaseline = 0x0000000000000065UL;
            using var counterBound = wrappingPersisted.Advance(
                O46TpmProvisioningStage.NvCounterBound, binding, nvName, rawCounterBaseline);
            Assert.Equal(rawCounterBaseline, counterBound.NvCounterBaseline);
            using var metadataCommitted = counterBound.Advance(
                O46TpmProvisioningStage.MetadataCommitted, binding);

            Assert.Equal(O46TpmProvisioningStage.MetadataCommitted, metadataCommitted.Stage);
            Assert.Equal(prepared.ProvisioningId, metadataCommitted.ProvisioningId);
            Assert.Equal(installationId, metadataCommitted.InstallationId);

            var finalBytes = metadataCommitted.Encode();
            try
            {
                using var decoded = O46TpmProvisioningIntent.Decode(
                    finalBytes, installationId, binding);
                Assert.Equal(O46TpmProvisioningStage.MetadataCommitted, decoded.Stage);
                Assert.Equal(rawCounterBaseline, decoded.NvCounterBaseline);
                Assert.Equal(prepared.ProvisioningId, decoded.ProvisioningId);
                Assert.Equal(signingName, decoded.CopySigningName());
                Assert.Equal(wrappingName, decoded.CopyWrappingName());
                Assert.Equal(nvName, decoded.CopyNvName());
                AssertAuthValuesArePreserved(metadataCommitted, decoded);
            }
            finally
            {
                CryptographicOperations.ZeroMemory(finalBytes);
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(signingName);
            CryptographicOperations.ZeroMemory(wrappingName);
            CryptographicOperations.ZeroMemory(nvName);
        }
    }

    [Fact]
    public void Names_must_be_bound_before_either_persistent_handle_stage()
    {
        var binding = CreateBinding();
        using var prepared = O46TpmProvisioningIntent.Create(Guid.CreateVersion7(), binding);

        Assert.Throws<InvalidOperationException>(() =>
            prepared.Advance(O46TpmProvisioningStage.SigningObjectPersisted, binding));
        Assert.Throws<InvalidOperationException>(() =>
            prepared.Advance(O46TpmProvisioningStage.WrappingObjectPersisted, binding));
    }

    [Fact]
    public void Transient_object_names_must_be_complete_and_distinct()
    {
        var binding = CreateBinding();
        using var prepared = O46TpmProvisioningIntent.Create(Guid.CreateVersion7(), binding);
        var signingName = NewName();
        var wrappingName = NewName();
        try
        {
            Assert.Throws<InvalidDataException>(() =>
                prepared.BindTransientObjectNames(binding, signingName.AsSpan(0, 20), wrappingName));

            Assert.Throws<CryptographicException>(() =>
                prepared.BindTransientObjectNames(binding, signingName, signingName));
        }
        finally
        {
            CryptographicOperations.ZeroMemory(signingName);
            CryptographicOperations.ZeroMemory(wrappingName);
        }
    }

    [Fact]
    public void Nv_counter_stage_requires_the_pre_pinned_name_exactly()
    {
        var binding = CreateBinding();
        var signingName = NewName();
        var wrappingName = NewName();
        var wrongNvName = NewName();
        var nvName = binding.DecodeExpectedName();

        try
        {
            using var prepared = O46TpmProvisioningIntent.Create(Guid.CreateVersion7(), binding);
            using var objects = prepared.BindTransientObjectNames(binding, signingName, wrappingName);
            using var signing = objects.Advance(O46TpmProvisioningStage.SigningObjectPersisted, binding);
            using var wrapping = signing.Advance(O46TpmProvisioningStage.WrappingObjectPersisted, binding);

            Assert.Throws<CryptographicException>(() =>
            {
                _ = wrapping.Advance(O46TpmProvisioningStage.NvCounterBound, binding, wrongNvName, 0x65UL);
            });
            Assert.Throws<CryptographicException>(() =>
            {
                _ = wrapping.Advance(O46TpmProvisioningStage.NvCounterBound, binding, nvName, 0);
            });
        }
        finally
        {
            CryptographicOperations.ZeroMemory(signingName);
            CryptographicOperations.ZeroMemory(wrappingName);
            CryptographicOperations.ZeroMemory(wrongNvName);
            CryptographicOperations.ZeroMemory(nvName);
        }
    }

    [Fact]
    public void Decoder_rejects_another_installation_binding_and_modified_version()
    {
        var installationId = Guid.CreateVersion7();
        var binding = CreateBinding();
        using var intent = O46TpmProvisioningIntent.Create(installationId, binding);
        var encoded = intent.Encode();

        try
        {
            Assert.Throws<CryptographicException>(() =>
                O46TpmProvisioningIntent.Decode(encoded, Guid.CreateVersion7(), binding));

            var wrongVersion = encoded.ToArray();
            wrongVersion[8] ^= 0x01;
            try
            {
                Assert.Throws<InvalidDataException>(() =>
                    O46TpmProvisioningIntent.Decode(wrongVersion, installationId, binding));
            }
            finally
            {
                CryptographicOperations.ZeroMemory(wrongVersion);
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(encoded);
        }
    }

    [Fact]
    public void Decoder_rejects_duplicate_auth_values_and_trailing_or_truncated_payloads()
    {
        var installationId = Guid.CreateVersion7();
        var binding = CreateBinding();
        using var intent = O46TpmProvisioningIntent.Create(installationId, binding);
        var encoded = intent.Encode();

        try
        {
            var duplicatedAuth = encoded.ToArray();
            var signingAuthOffset =
                8 + 1 + 16 + 16 + 1 + sizeof(uint) + sizeof(uint) + sizeof(ulong) +
                (O46TpmProvisioningIntent.NameLength * 3);
            var wrappingAuthOffset = signingAuthOffset + O46TpmProvisioningIntent.AuthValueLength;
            duplicatedAuth.AsSpan(
                    signingAuthOffset, O46TpmProvisioningIntent.AuthValueLength)
                .CopyTo(duplicatedAuth.AsSpan(
                    wrappingAuthOffset, O46TpmProvisioningIntent.AuthValueLength));
            try
            {
                Assert.Throws<CryptographicException>(() =>
                    O46TpmProvisioningIntent.Decode(duplicatedAuth, installationId, binding));
            }
            finally
            {
                CryptographicOperations.ZeroMemory(duplicatedAuth);
            }

            var trailing = new byte[encoded.Length + 1];
            encoded.CopyTo(trailing, 0);
            try
            {
                Assert.Throws<InvalidDataException>(() =>
                    O46TpmProvisioningIntent.Decode(trailing, installationId, binding));
            }
            finally
            {
                CryptographicOperations.ZeroMemory(trailing);
            }

            Assert.Throws<InvalidDataException>(() =>
                O46TpmProvisioningIntent.Decode(
                    encoded.AsSpan(0, encoded.Length - 1), installationId, binding));
        }
        finally
        {
            CryptographicOperations.ZeroMemory(encoded);
        }
    }

    [Fact]
    public void Disposed_intent_does_not_expose_auth_values()
    {
        var binding = CreateBinding();
        var intent = O46TpmProvisioningIntent.Create(Guid.CreateVersion7(), binding);
        intent.Dispose();

        Assert.Throws<ObjectDisposedException>(intent.CopySigningAuthValue);
        Assert.Throws<ObjectDisposedException>(intent.CopyWrappingAuthValue);
        Assert.Throws<ObjectDisposedException>(intent.CopyNvAuthValue);
    }

    private static void AssertAuthValuesArePreserved(
        O46TpmProvisioningIntent expected,
        O46TpmProvisioningIntent actual)
    {
        var expectedSigning = expected.CopySigningAuthValue();
        var expectedWrapping = expected.CopyWrappingAuthValue();
        var expectedNv = expected.CopyNvAuthValue();
        var actualSigning = actual.CopySigningAuthValue();
        var actualWrapping = actual.CopyWrappingAuthValue();
        var actualNv = actual.CopyNvAuthValue();
        try
        {
            Assert.Equal(expectedSigning, actualSigning);
            Assert.Equal(expectedWrapping, actualWrapping);
            Assert.Equal(expectedNv, actualNv);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(expectedSigning);
            CryptographicOperations.ZeroMemory(expectedWrapping);
            CryptographicOperations.ZeroMemory(expectedNv);
            CryptographicOperations.ZeroMemory(actualSigning);
            CryptographicOperations.ZeroMemory(actualWrapping);
            CryptographicOperations.ZeroMemory(actualNv);
        }
    }
}
