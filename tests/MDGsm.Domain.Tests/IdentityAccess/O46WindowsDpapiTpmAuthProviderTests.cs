using System.Runtime.Versioning;
using System.Security.Cryptography;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

[SupportedOSPlatform("windows")]
public sealed class O46WindowsDpapiTpmAuthProviderTests
{
    private static readonly uint NvAttributes =
        0x00000010u | 0x00000004u | 0x00040000u | 0x02000000u;

    [Fact]
    public void Nv_provider_returns_only_the_pinned_index_auth_and_zeroes_decrypted_metadata()
    {
        if (!OperatingSystem.IsWindows()) return;

        var installationId = Guid.CreateVersion7();
        var binding = CreateBinding();
        var signName = CreateName();
        var wrapName = CreateName();
        var signAuth = RandomNumberGenerator.GetBytes(32);
        var wrapAuth = RandomNumberGenerator.GetBytes(32);
        var nvAuth = RandomNumberGenerator.GetBytes(32);
        byte[]? encoded = null;
        byte[]? actual = null;

        try
        {
            using var metadata = O46TpmPersistentObjectMetadata.Create(
                installationId, signName, signAuth, wrapName, wrapAuth, binding, 0x0000000000000065UL, nvAuth);
            encoded = metadata.EncodeForProvisioning();

            var fakeStore = new FakeSecretStore(encoded);
            var provider = new O46WindowsDpapiTpmAuthProvider(
                fakeStore, binding, installationId);

            actual = provider.GetNvIndexAuthorization(binding.NvIndex);
            Assert.Equal(nvAuth, actual);
            Assert.Equal(0x0000000000000065UL,
                provider.GetInitialCounterBaseline(binding.NvIndex));
            Assert.NotNull(fakeStore.LastReturnedPayload);
            Assert.All(fakeStore.LastReturnedPayload!, value => Assert.Equal((byte)0, value));

            Assert.Throws<UnauthorizedAccessException>(() =>
                provider.GetNvIndexAuthorization(binding.NvIndex + 1));
            Assert.Throws<NotSupportedException>(
                provider.GetOwnerHierarchyAuthorization);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(signName);
            CryptographicOperations.ZeroMemory(wrapName);
            CryptographicOperations.ZeroMemory(signAuth);
            CryptographicOperations.ZeroMemory(wrapAuth);
            CryptographicOperations.ZeroMemory(nvAuth);
            if (encoded is not null) CryptographicOperations.ZeroMemory(encoded);
            if (actual is not null) CryptographicOperations.ZeroMemory(actual);
        }
    }

    private static O46TpmNvCounterBinding CreateBinding()
    {
        var name = CreateName();
        try
        {
            return new O46TpmNvCounterBinding(
                0x00004620,
                Convert.ToHexString(name),
                NvAttributes,
                O46TpmNvAuthorizationMode.NvIndexAuthValue);
        }
        finally { CryptographicOperations.ZeroMemory(name); }
    }

    private static byte[] CreateName()
    {
        var result = new byte[O46TpmPersistentObjectMetadata.TpmSha256NameLength];
        result[1] = 0x0B;
        RandomNumberGenerator.Fill(result.AsSpan(2));
        return result;
    }

    private sealed class FakeSecretStore(byte[] payload) : IO46TpmMetadataSecretStore
    {
        public byte[]? LastReturnedPayload { get; private set; }

        public byte[] ReadMetadataForCurrentService()
        {
            LastReturnedPayload = payload.ToArray();
            return LastReturnedPayload;
        }
    }
}
