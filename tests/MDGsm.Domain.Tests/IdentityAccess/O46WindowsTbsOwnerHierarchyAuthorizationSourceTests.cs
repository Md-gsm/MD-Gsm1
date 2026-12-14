using System.Security.Cryptography;
using System.Runtime.Versioning;
using Xunit;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;

namespace MDGsm.Domain.Tests.IdentityAccess;

[SupportedOSPlatform("windows")]
public sealed class O46WindowsTbsOwnerHierarchyAuthorizationSourceTests
{
    private const uint Success = 0;
    private const uint OwnerAuthNotFound = 0x80284015;
    private const uint TpmNotFound = 0x8028400F;
    private const uint InternalError = 0x80284001;

    [Fact]
    public void Reads_only_the_windows_tpm20_storage_owner_authorization_and_clears_native_buffer()
    {
        var expected = Enumerable.Range(1, 32).Select(value => (byte)value).ToArray();
        var native = new FakeNativeApi(expected);
        var source = new O46WindowsTbsOwnerHierarchyAuthorizationSource(native);

        var actual = source.GetOwnerHierarchyAuthorization();

        Assert.Equal(expected, actual);
        Assert.Equal(1, native.CreateCalls);
        Assert.Equal(1, native.ReadCalls);
        Assert.Equal(1, native.CloseCalls);
        Assert.NotNull(native.LastOutputBuffer);
        Assert.All(native.LastOutputBuffer!, value => Assert.Equal((byte)0, value));

        CryptographicOperations.ZeroMemory(expected);
        CryptographicOperations.ZeroMemory(actual);
    }

    [Fact]
    public void Missing_storage_owner_authorization_fails_closed_without_empty_fallback()
    {
        var native = new FakeNativeApi(Array.Empty<byte>())
        {
            ReadStatus = OwnerAuthNotFound
        };
        var source = new O46WindowsTbsOwnerHierarchyAuthorizationSource(native);

        var exception = Assert.Throws<CryptographicException>(
            source.GetOwnerHierarchyAuthorization);

        Assert.Contains("TBS_E_OWNERAUTH_NOT_FOUND", exception.Message);
        Assert.Equal(1, native.ReadCalls);
        Assert.Equal(1, native.CloseCalls);
        Assert.NotNull(native.LastOutputBuffer);
        Assert.All(native.LastOutputBuffer!, value => Assert.Equal((byte)0, value));
    }

    [Fact]
    public void Empty_authorization_is_rejected_even_when_tbs_reports_success()
    {
        var native = new FakeNativeApi(Array.Empty<byte>());
        var source = new O46WindowsTbsOwnerHierarchyAuthorizationSource(native);

        var exception = Assert.Throws<CryptographicException>(
            source.GetOwnerHierarchyAuthorization);

        Assert.Contains("empty or invalid", exception.Message);
        Assert.Equal(1, native.CloseCalls);
        Assert.NotNull(native.LastOutputBuffer);
        Assert.All(native.LastOutputBuffer!, value => Assert.Equal((byte)0, value));
    }

    [Fact]
    public void Tpm_context_creation_failure_does_not_attempt_owner_auth_fallback()
    {
        var native = new FakeNativeApi(Array.Empty<byte>())
        {
            CreateStatus = TpmNotFound
        };
        var source = new O46WindowsTbsOwnerHierarchyAuthorizationSource(native);

        Assert.Throws<CryptographicException>(
            source.GetOwnerHierarchyAuthorization);

        Assert.Equal(1, native.CreateCalls);
        Assert.Equal(0, native.ReadCalls);
        Assert.Equal(0, native.CloseCalls);
    }

    [Fact]
    public void Tbs_context_close_failure_discards_and_zeroes_retrieved_authorization()
    {
        var native = new FakeNativeApi(Enumerable.Repeat((byte)0xA7, 32).ToArray())
        {
            CloseStatus = InternalError
        };
        var source = new O46WindowsTbsOwnerHierarchyAuthorizationSource(native);

        Assert.Throws<CryptographicException>(
            source.GetOwnerHierarchyAuthorization);

        Assert.Equal(1, native.CloseCalls);
        Assert.NotNull(native.LastOutputBuffer);
        Assert.All(native.LastOutputBuffer!, value => Assert.Equal((byte)0, value));
    }

    private sealed class FakeNativeApi(byte[] ownerAuthorization)
        : O46WindowsTbsOwnerHierarchyAuthorizationSource.IO46TbsOwnerAuthNativeApi
    {
        public uint CreateStatus { get; init; } = Success;
        public uint ReadStatus { get; init; } = Success;
        public uint CloseStatus { get; init; } = Success;
        public int CreateCalls { get; private set; }
        public int ReadCalls { get; private set; }
        public int CloseCalls { get; private set; }
        public byte[]? LastOutputBuffer { get; private set; }

        public uint CreateTpm20Context(out IntPtr context)
        {
            CreateCalls++;
            context = CreateStatus == Success ? new IntPtr(123) : IntPtr.Zero;
            return CreateStatus;
        }

        public uint GetStorageOwnerAuthorization(
            IntPtr context,
            byte[] outputBuffer,
            ref uint outputBufferLength)
        {
            ReadCalls++;
            LastOutputBuffer = outputBuffer;
            if (ReadStatus != Success)
                return ReadStatus;

            if (ownerAuthorization.Length > outputBuffer.Length)
            {
                outputBufferLength = checked((uint)ownerAuthorization.Length);
                return 0x80284005;
            }

            ownerAuthorization.CopyTo(outputBuffer, 0);
            outputBufferLength = checked((uint)ownerAuthorization.Length);
            return Success;
        }

        public uint CloseContext(IntPtr context)
        {
            CloseCalls++;
            return CloseStatus;
        }
    }
}
