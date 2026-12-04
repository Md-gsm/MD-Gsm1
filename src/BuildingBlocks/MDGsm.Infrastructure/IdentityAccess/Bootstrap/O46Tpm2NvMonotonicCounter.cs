using System.Buffers.Binary;
using System.Runtime.Versioning;
using System.Security.Cryptography;
using Tpm2Lib;

namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

/// <summary>
/// Selects the authorization source for an already provisioned TPM NV counter.
/// This is metadata only; it does not provision or retrieve any authorization
/// secret. A separately reviewed provider must supply the existing authorization.
/// </summary>
public enum O46TpmNvAuthorizationMode
{
    OwnerHierarchy = 1,
    NvIndexAuthValue = 2
}

/// <summary>
/// Immutable pin for one pre-provisioned TPM 2.0 NV counter.
/// NvIndex is the 24-bit NV index number passed to TpmHandle.NV.
/// ExpectedNvNameHex is the complete TPM Name (SHA-256 nameAlg prefix + digest).
/// ExpectedAttributes excludes the TPM-managed WRITTEN bit.
/// </summary>
public sealed record O46TpmNvCounterBinding(
    uint NvIndex,
    string ExpectedNvNameHex,
    uint ExpectedAttributes,
    O46TpmNvAuthorizationMode AuthorizationMode)
{
    private const uint NvCounter = 0x00000010;
    private const uint NvOwnerWrite = 0x00000002;
    private const uint NvAuthWrite = 0x00000004;
    private const uint NvOwnerRead = 0x00020000;
    private const uint NvAuthRead = 0x00040000;
    private const uint NvNoDa = 0x02000000;
    private const uint NvWritten = 0x20000000;

    public O46TpmNvCounterBinding Validate()
    {
        if (NvIndex is 0 or > 0x00FFFFFF)
            throw new ArgumentOutOfRangeException(nameof(NvIndex),
                "A TPM 2.0 NV index number must fit the 24-bit NV handle range.");

        if (!TryDecodeExpectedName(out var name) || name.Length != 34 ||
            name[0] != 0x00 || name[1] != 0x0B)
        {
            throw new ArgumentException(
                "The pinned TPM NV Name must be the 34-byte SHA-256 Name (000B || digest).",
                nameof(ExpectedNvNameHex));
        }

        CryptographicOperations.ZeroMemory(name);

        var allowed = NvCounter | NvOwnerWrite | NvAuthWrite |
            NvOwnerRead | NvAuthRead | NvNoDa;
        if ((ExpectedAttributes & ~allowed) != 0 ||
            (ExpectedAttributes & NvCounter) == 0)
        {
            throw new ArgumentException(
                "The pinned TPM NV attributes must describe only a counter and an explicitly supported read/write authorization mode.",
                nameof(ExpectedAttributes));
        }

        var ownerPair = (ExpectedAttributes & (NvOwnerRead | NvOwnerWrite)) ==
            (NvOwnerRead | NvOwnerWrite);
        var indexPair = (ExpectedAttributes & (NvAuthRead | NvAuthWrite)) ==
            (NvAuthRead | NvAuthWrite);

        if (AuthorizationMode == O46TpmNvAuthorizationMode.OwnerHierarchy)
        {
            if (!ownerPair || indexPair ||
                (ExpectedAttributes & (NvOwnerRead | NvOwnerWrite | NvAuthRead | NvAuthWrite)) !=
                (NvOwnerRead | NvOwnerWrite))
            {
                throw new ArgumentException(
                    "OwnerHierarchy mode requires exactly OWNERREAD and OWNERWRITE authorization attributes.",
                    nameof(ExpectedAttributes));
            }
        }
        else if (AuthorizationMode == O46TpmNvAuthorizationMode.NvIndexAuthValue)
        {
            if (!indexPair || ownerPair ||
                (ExpectedAttributes & (NvOwnerRead | NvOwnerWrite | NvAuthRead | NvAuthWrite)) !=
                (NvAuthRead | NvAuthWrite))
            {
                throw new ArgumentException(
                    "NvIndexAuthValue mode requires exactly AUTHREAD and AUTHWRITE authorization attributes.",
                    nameof(ExpectedAttributes));
            }
        }
        else
        {
            throw new ArgumentOutOfRangeException(nameof(AuthorizationMode));
        }

        return this;
    }

    internal byte[] DecodeExpectedName()
    {
        Validate();
        return Convert.FromHexString(ExpectedNvNameHex);
    }

    internal bool TryDecodeExpectedName(out byte[] name)
    {
        if (string.IsNullOrWhiteSpace(ExpectedNvNameHex))
        {
            name = Array.Empty<byte>();
            return false;
        }

        try
        {
            name = Convert.FromHexString(ExpectedNvNameHex);
            return name.Length == 34 && name[0] == 0 && name[1] == 0x0B;
        }
        catch (FormatException)
        {
            name = Array.Empty<byte>();
            return false;
        }
    }

    internal bool MatchesPublicArea(NvPublic publicArea, ReadOnlySpan<byte> actualName)
    {
        ArgumentNullException.ThrowIfNull(publicArea);
        Validate();

        if (publicArea.nameAlg != TpmAlgId.Sha256 || publicArea.dataSize != sizeof(ulong))
            return false;

        var actualAttributes = (uint)publicArea.attributes & ~NvWritten;
        if (actualAttributes != ExpectedAttributes)
            return false;

        var expectedName = Convert.FromHexString(ExpectedNvNameHex);
        try
        {
            return CryptographicOperations.FixedTimeEquals(actualName, expectedName);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(expectedName);
        }
    }

    public override string ToString() =>
        $"TPM-NV-Counter:{NvIndex:X6}:{AuthorizationMode}";
}

/// <summary>
/// Supplies authorization material for the existing NV index. Implementations
/// must obtain it from an independently approved protected source. No provider
/// or secret-provisioning path is registered by the API host in this change.
/// </summary>
public interface IO46TpmNvAuthorizationProvider
{
    byte[] GetOwnerHierarchyAuthorization();
    byte[] GetNvIndexAuthorization(uint nvIndex);
}

/// <summary>
/// Supplies the immutable raw TPM NV counter value captured after the
/// one-time initialization increment. Runtime exposes raw-minus-baseline to
/// the Journal so its sequence-zero genesis is independent of TPM lifetime
/// counter allocation history.
/// </summary>
public interface IO46TpmNvCounterBaselineProvider
{
    ulong GetInitialCounterBaseline(uint nvIndex);
}

public interface IO46TpmNvCounterSession : IDisposable
{
    ulong ReadCounter();
    void IncrementOnce();
}

public interface IO46TpmNvCounterSessionFactory
{
    IO46TpmNvCounterSession Open(O46TpmNvCounterBinding binding);
}

/// <summary>
/// Adapter from the durable Journal's monotonic-counter port to a strict
/// TPM 2.0 NV counter session. An uninitialized/missing/unauthorized TPM index
/// is an error; it is never mapped to zero and never created or reset here.
/// </summary>
public sealed class O46Tpm2NvMonotonicCounter(
    O46TpmNvCounterBinding binding,
    ulong initialRawCounterBaseline,
    IO46TpmNvCounterSessionFactory sessionFactory) : IO46MonotonicCounter
{
    private readonly O46TpmNvCounterBinding _binding =
        (binding ?? throw new ArgumentNullException(nameof(binding))).Validate();

    private readonly ulong _initialRawCounterBaseline = initialRawCounterBaseline != 0
        ? initialRawCounterBaseline
        : throw new ArgumentOutOfRangeException(
            nameof(initialRawCounterBaseline),
            "O-46 Runtime requires the immutable non-zero raw TPM NV counter baseline captured during provisioning.");

    private readonly IO46TpmNvCounterSessionFactory _sessionFactory =
        sessionFactory ?? throw new ArgumentNullException(nameof(sessionFactory));

    public Task<ulong> ReadAsync(CancellationToken cancellationToken)
    {
        return Task.Run(() =>
        {
            cancellationToken.ThrowIfCancellationRequested();
            using var session = _sessionFactory.Open(_binding)
                ?? throw new InvalidOperationException("The O-46 TPM session factory returned no session.");
            // TPM_RC_NV_UNINITIALIZED and every other TPM error deliberately
            // propagate. The persisted baseline is the exact raw value after
            // first NV initialization; never hardcode 1 or synthesize zero.
            var rawValue = session.ReadCounter();
            if (rawValue < _initialRawCounterBaseline)
                throw new CryptographicException(
                    "The O-46 TPM NV counter is below its immutable provisioning baseline; TPM replacement, clear or rollback is suspected.");
            return rawValue - _initialRawCounterBaseline;
        }, CancellationToken.None);
    }

    public Task IncrementOnceAsync(CancellationToken cancellationToken)
    {
        return Task.Run(() =>
        {
            cancellationToken.ThrowIfCancellationRequested();
            using var session = _sessionFactory.Open(_binding)
                ?? throw new InvalidOperationException("The O-46 TPM session factory returned no session.");
            // One call, no automatic retry. The Journal store reads the
            // authoritative counter after an ambiguous acknowledgement.
            session.IncrementOnce();
        }, CancellationToken.None);
    }
}

/// <summary>
/// Microsoft TSS.MSR / Windows TBS implementation. It opens only an existing
/// NV index, checks its complete Name and public contract, and then exposes
/// only NV_Read/NV_Increment. It never calls NV_DefineSpace/NV_UndefineSpace,
/// hierarchy-change, reset, or any provisioning command.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class O46TssTpmNvCounterSessionFactory(
    IO46TpmNvAuthorizationProvider authorizationProvider) : IO46TpmNvCounterSessionFactory
{
    private readonly IO46TpmNvAuthorizationProvider _authorizationProvider =
        authorizationProvider ?? throw new ArgumentNullException(nameof(authorizationProvider));

    public IO46TpmNvCounterSession Open(O46TpmNvCounterBinding binding)
    {
        ArgumentNullException.ThrowIfNull(binding);
        binding.Validate();

        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("The O-46 production TPM transport requires Windows TPM Base Services.");

        TbsDevice? device = new();
        Tpm2? tpm = null;
        TpmHandle? nvHandle = null;
        TpmHandle? authorizationHandle = null;
        byte[]? authorization = null;

        try
        {
            device.Connect();
            tpm = new Tpm2(device);
            device = null; // Tpm2 owns and disposes the TBS device from this point.

            nvHandle = TpmHandle.NV(binding.NvIndex);

            if (binding.AuthorizationMode == O46TpmNvAuthorizationMode.OwnerHierarchy)
            {
                authorization = _authorizationProvider.GetOwnerHierarchyAuthorization()
                    ?? throw new InvalidOperationException("The TPM authorization provider returned null Owner authorization.");
                tpm.OwnerAuth = new AuthValue(authorization);
                authorizationHandle = TpmHandle.RhOwner;
            }
            else
            {
                authorization = _authorizationProvider.GetNvIndexAuthorization(binding.NvIndex)
                    ?? throw new InvalidOperationException("The TPM authorization provider returned null NV-index authorization.");
                nvHandle.SetAuth(authorization);
                authorizationHandle = nvHandle;
            }

            // AuthValue/TpmHandle constructors copy their input. Clear the
            // provider-returned copy immediately after binding it to TSS.
            CryptographicOperations.ZeroMemory(authorization);
            authorization = null;

            var publicArea = tpm.NvReadPublic(nvHandle, out var actualName);
            try
            {
                if (publicArea.nvIndex != nvHandle ||
                    !binding.MatchesPublicArea(publicArea, actualName))
                    throw new CryptographicException(
                        "The existing TPM NV index does not match the pinned O-46 counter Name, SHA-256 public area, attributes or data size.");

                nvHandle.SetName(actualName);
            }
            finally
            {
                CryptographicOperations.ZeroMemory(actualName);
            }

            return new TssSession(tpm, nvHandle, authorizationHandle, binding.AuthorizationMode);
        }
        catch
        {
            if (authorization is not null)
                CryptographicOperations.ZeroMemory(authorization);

            if (nvHandle is not null && binding.AuthorizationMode == O46TpmNvAuthorizationMode.NvIndexAuthValue)
            {
                var boundAuth = nvHandle.Auth;
                if (boundAuth is not null)
                    CryptographicOperations.ZeroMemory(boundAuth);
                nvHandle.SetAuth(new AuthValue());
            }

            if (tpm is not null)
            {
                if (tpm.OwnerAuth?.AuthVal is { Length: > 0 } ownerAuth)
                    CryptographicOperations.ZeroMemory(ownerAuth);
                tpm.OwnerAuth = new AuthValue();
                tpm.Dispose();
            }
            else
            {
                device?.Dispose();
            }

            throw;
        }
    }

    private sealed class TssSession(
        Tpm2 tpm,
        TpmHandle nvHandle,
        TpmHandle authorizationHandle,
        O46TpmNvAuthorizationMode authorizationMode) : IO46TpmNvCounterSession
    {
        private Tpm2? _tpm = tpm;
        private TpmHandle? _nvHandle = nvHandle;
        private TpmHandle? _authorizationHandle = authorizationHandle;
        private readonly O46TpmNvAuthorizationMode _authorizationMode = authorizationMode;

        public ulong ReadCounter()
        {
            var context = _tpm ?? throw new ObjectDisposedException(nameof(TssSession));
            var index = _nvHandle ?? throw new ObjectDisposedException(nameof(TssSession));
            var authHandle = _authorizationHandle ?? throw new ObjectDisposedException(nameof(TssSession));

            var bytes = context.NvRead(authHandle, index, sizeof(ulong), 0);
            try
            {
                if (bytes is not { Length: sizeof(ulong) })
                    throw new InvalidDataException("The O-46 TPM NV counter did not return exactly eight bytes.");

                return BinaryPrimitives.ReadUInt64BigEndian(bytes);
            }
            finally
            {
                if (bytes is not null)
                    CryptographicOperations.ZeroMemory(bytes);
            }
        }

        public void IncrementOnce()
        {
            var context = _tpm ?? throw new ObjectDisposedException(nameof(TssSession));
            var index = _nvHandle ?? throw new ObjectDisposedException(nameof(TssSession));
            var authHandle = _authorizationHandle ?? throw new ObjectDisposedException(nameof(TssSession));
            context.NvIncrement(authHandle, index);
        }

        public void Dispose()
        {
            var context = Interlocked.Exchange(ref _tpm, null);
            var index = Interlocked.Exchange(ref _nvHandle, null);
            Interlocked.Exchange(ref _authorizationHandle, null);

            if (index is not null && _authorizationMode == O46TpmNvAuthorizationMode.NvIndexAuthValue)
            {
                var boundAuth = index.Auth;
                if (boundAuth is not null)
                    CryptographicOperations.ZeroMemory(boundAuth);
                index.SetAuth(new AuthValue());
            }

            if (context is not null)
            {
                if (context.OwnerAuth?.AuthVal is { Length: > 0 } ownerAuth)
                    CryptographicOperations.ZeroMemory(ownerAuth);
                context.OwnerAuth = new AuthValue();
                context.Dispose();
            }
        }
    }
}
