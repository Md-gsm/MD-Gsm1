using System.Security.Cryptography;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

public sealed class O46TpmPersistentObjectMetadataTests
{
    private static readonly uint NvAttributes =
        0x00000010u | // TPMA_NV_COUNTER
        0x00000004u | // TPMA_NV_AUTHWRITE
        0x00040000u | // TPMA_NV_AUTHREAD
        0x02000000u;  // TPMA_NV_NO_DA

    private static O46TpmNvCounterBinding CreateNvBinding(uint index = 0x00004620)
    {
        var name = new byte[O46TpmPersistentObjectMetadata.TpmSha256NameLength];
        name[0] = 0x00;
        name[1] = 0x0B;
        RandomNumberGenerator.Fill(name.AsSpan(2));
        return new O46TpmNvCounterBinding(
            index,
            Convert.ToHexString(name),
            NvAttributes,
            O46TpmNvAuthorizationMode.NvIndexAuthValue);
    }

    private static byte[] CreateName()
    {
        var name = new byte[O46TpmPersistentObjectMetadata.TpmSha256NameLength];
        name[0] = 0x00;
        name[1] = 0x0B;
        RandomNumberGenerator.Fill(name.AsSpan(2));
        return name;
    }

    [Fact]
    public void Metadata_roundtrips_with_exact_installation_handles_names_and_independent_auth_values()
    {
        var installationId = Guid.CreateVersion7();
        var binding = CreateNvBinding();
        var signingName = CreateName();
        var wrappingName = CreateName();
        var signingAuth = RandomNumberGenerator.GetBytes(O46TpmPersistentObjectMetadata.AuthValueLength);
        var wrappingAuth = RandomNumberGenerator.GetBytes(O46TpmPersistentObjectMetadata.AuthValueLength);
        var nvAuth = RandomNumberGenerator.GetBytes(O46TpmPersistentObjectMetadata.AuthValueLength);

        try
        {
            using var created = O46TpmPersistentObjectMetadata.Create(
                installationId, signingName, signingAuth,
                wrappingName, wrappingAuth, binding, 0x0000000000000065UL, nvAuth);
            var encoded = created.EncodeForProvisioning();
            try
            {
                Assert.Equal(O46TpmPersistentObjectMetadata.ExpectedEncodedLength, encoded.Length);
                using var decoded = O46TpmPersistentObjectMetadata.Decode(
                    encoded, installationId, binding);

                Assert.Equal(installationId, decoded.InstallationId);
                Assert.Equal(O46TpmPersistentObjectMetadata.SigningPersistentHandle, decoded.SigningHandle);
                Assert.Equal(O46TpmPersistentObjectMetadata.WrappingPersistentHandle, decoded.WrappingHandle);
                Assert.Equal(binding.NvIndex, decoded.NvIndex);
                Assert.Equal(binding.ExpectedAttributes, decoded.NvAttributes);
                Assert.Equal(0x0000000000000065UL, decoded.NvCounterBaseline);

                var actualSignName = decoded.SigningName.ToArray();
                var actualWrapName = decoded.WrappingName.ToArray();
                var actualNvName = decoded.NvName.ToArray();
                var actualSignAuth = decoded.CopySigningAuthValue();
                var actualWrapAuth = decoded.CopyWrappingAuthValue();
                var actualNvAuth = decoded.CopyNvAuthValue();
                try
                {
                    Assert.Equal(signingName, actualSignName);
                    Assert.Equal(wrappingName, actualWrapName);
                    Assert.Equal(binding.DecodeExpectedName(), actualNvName);
                    Assert.Equal(signingAuth, actualSignAuth);
                    Assert.Equal(wrappingAuth, actualWrapAuth);
                    Assert.Equal(nvAuth, actualNvAuth);
                }
                finally
                {
                    CryptographicOperations.ZeroMemory(actualSignName);
                    CryptographicOperations.ZeroMemory(actualWrapName);
                    CryptographicOperations.ZeroMemory(actualNvName);
                    CryptographicOperations.ZeroMemory(actualSignAuth);
                    CryptographicOperations.ZeroMemory(actualWrapAuth);
                    CryptographicOperations.ZeroMemory(actualNvAuth);
                }
            }
            finally
            {
                CryptographicOperations.ZeroMemory(encoded);
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(signingName);
            CryptographicOperations.ZeroMemory(wrappingName);
            CryptographicOperations.ZeroMemory(signingAuth);
            CryptographicOperations.ZeroMemory(wrappingAuth);
            CryptographicOperations.ZeroMemory(nvAuth);
        }
    }

    [Fact]
    public void Decoder_rejects_another_installation_binding()
    {
        var installationId = Guid.CreateVersion7();
        var binding = CreateNvBinding();
        var signName = CreateName();
        var wrapName = CreateName();
        var signAuth = RandomNumberGenerator.GetBytes(32);
        var wrapAuth = RandomNumberGenerator.GetBytes(32);
        var nvAuth = RandomNumberGenerator.GetBytes(32);

        try
        {
            using var metadata = O46TpmPersistentObjectMetadata.Create(
                installationId, signName, signAuth, wrapName, wrapAuth, binding, 0x0000000000000065UL, nvAuth);
            var encoded = metadata.EncodeForProvisioning();
            try
            {
                Assert.Throws<CryptographicException>(() =>
                    O46TpmPersistentObjectMetadata.Decode(encoded, Guid.CreateVersion7(), binding));
            }
            finally { CryptographicOperations.ZeroMemory(encoded); }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(signName);
            CryptographicOperations.ZeroMemory(wrapName);
            CryptographicOperations.ZeroMemory(signAuth);
            CryptographicOperations.ZeroMemory(wrapAuth);
            CryptographicOperations.ZeroMemory(nvAuth);
        }
    }

    [Fact]
    public void Decoder_rejects_nv_name_or_attributes_that_do_not_match_the_pinned_binding()
    {
        var installationId = Guid.CreateVersion7();
        var binding = CreateNvBinding();
        var signName = CreateName();
        var wrapName = CreateName();
        var signAuth = RandomNumberGenerator.GetBytes(32);
        var wrapAuth = RandomNumberGenerator.GetBytes(32);
        var nvAuth = RandomNumberGenerator.GetBytes(32);
        var otherBinding = CreateNvBinding(binding.NvIndex);

        try
        {
            using var metadata = O46TpmPersistentObjectMetadata.Create(
                installationId, signName, signAuth, wrapName, wrapAuth, binding, 0x0000000000000065UL, nvAuth);
            var encoded = metadata.EncodeForProvisioning();
            try
            {
                Assert.Throws<CryptographicException>(() =>
                    O46TpmPersistentObjectMetadata.Decode(encoded, installationId, otherBinding));
            }
            finally { CryptographicOperations.ZeroMemory(encoded); }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(signName);
            CryptographicOperations.ZeroMemory(wrapName);
            CryptographicOperations.ZeroMemory(signAuth);
            CryptographicOperations.ZeroMemory(wrapAuth);
            CryptographicOperations.ZeroMemory(nvAuth);
        }
    }

    [Fact]
    public void Decoder_rejects_a_persistent_handle_outside_the_reserved_pair()
    {
        var installationId = Guid.CreateVersion7();
        var binding = CreateNvBinding();
        var signName = CreateName();
        var wrapName = CreateName();
        var signAuth = RandomNumberGenerator.GetBytes(32);
        var wrapAuth = RandomNumberGenerator.GetBytes(32);
        var nvAuth = RandomNumberGenerator.GetBytes(32);

        try
        {
            using var metadata = O46TpmPersistentObjectMetadata.Create(
                installationId, signName, signAuth, wrapName, wrapAuth, binding, 0x0000000000000065UL, nvAuth);
            var encoded = metadata.EncodeForProvisioning();
            try
            {
                // Signing handle is the first 32-bit field after magic/version/GUID.
                encoded[25] ^= 0x01;
                Assert.Throws<InvalidDataException>(() =>
                    O46TpmPersistentObjectMetadata.Decode(encoded, installationId, binding));
            }
            finally { CryptographicOperations.ZeroMemory(encoded); }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(signName);
            CryptographicOperations.ZeroMemory(wrapName);
            CryptographicOperations.ZeroMemory(signAuth);
            CryptographicOperations.ZeroMemory(wrapAuth);
            CryptographicOperations.ZeroMemory(nvAuth);
        }
    }

    [Fact]
    public void Create_rejects_reused_auth_values()
    {
        var installationId = Guid.CreateVersion7();
        var binding = CreateNvBinding();
        var signName = CreateName();
        var wrapName = CreateName();
        var sharedAuth = RandomNumberGenerator.GetBytes(32);
        var nvAuth = RandomNumberGenerator.GetBytes(32);
        try
        {
            Assert.Throws<CryptographicException>(() =>
            {
                using var _ = O46TpmPersistentObjectMetadata.Create(
                    installationId, signName, sharedAuth, wrapName, sharedAuth, binding, 0x0000000000000065UL, nvAuth);
            });
        }
        finally
        {
            CryptographicOperations.ZeroMemory(signName);
            CryptographicOperations.ZeroMemory(wrapName);
            CryptographicOperations.ZeroMemory(sharedAuth);
            CryptographicOperations.ZeroMemory(nvAuth);
        }
    }

    [Fact]
    public void Metadata_rejects_a_missing_raw_counter_baseline()
    {
        var installationId = Guid.CreateVersion7();
        var binding = CreateNvBinding();
        var signName = CreateName();
        var wrapName = CreateName();
        var signAuth = RandomNumberGenerator.GetBytes(32);
        var wrapAuth = RandomNumberGenerator.GetBytes(32);
        var nvAuth = RandomNumberGenerator.GetBytes(32);
        try
        {
            Assert.Throws<CryptographicException>(() =>
                O46TpmPersistentObjectMetadata.Create(
                    installationId, signName, signAuth, wrapName, wrapAuth,
                    binding, 0UL, nvAuth));
        }
        finally
        {
            CryptographicOperations.ZeroMemory(signName);
            CryptographicOperations.ZeroMemory(wrapName);
            CryptographicOperations.ZeroMemory(signAuth);
            CryptographicOperations.ZeroMemory(wrapAuth);
            CryptographicOperations.ZeroMemory(nvAuth);
        }
    }

    [Fact]
    public void Decoder_rejects_trailing_or_truncated_bytes()
    {
        var installationId = Guid.CreateVersion7();
        var binding = CreateNvBinding();
        var signName = CreateName();
        var wrapName = CreateName();
        var signAuth = RandomNumberGenerator.GetBytes(32);
        var wrapAuth = RandomNumberGenerator.GetBytes(32);
        var nvAuth = RandomNumberGenerator.GetBytes(32);

        try
        {
            using var metadata = O46TpmPersistentObjectMetadata.Create(
                installationId, signName, signAuth, wrapName, wrapAuth, binding, 0x0000000000000065UL, nvAuth);
            var encoded = metadata.EncodeForProvisioning();
            try
            {
                var trailing = new byte[encoded.Length + 1];
                encoded.CopyTo(trailing, 0);
                Assert.Throws<InvalidDataException>(() =>
                    O46TpmPersistentObjectMetadata.Decode(trailing, installationId, binding));
                CryptographicOperations.ZeroMemory(trailing);

                Assert.Throws<InvalidDataException>(() =>
                    O46TpmPersistentObjectMetadata.Decode(
                        encoded.AsSpan(0, encoded.Length - 1), installationId, binding));
            }
            finally { CryptographicOperations.ZeroMemory(encoded); }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(signName);
            CryptographicOperations.ZeroMemory(wrapName);
            CryptographicOperations.ZeroMemory(signAuth);
            CryptographicOperations.ZeroMemory(wrapAuth);
            CryptographicOperations.ZeroMemory(nvAuth);
        }
    }
}
