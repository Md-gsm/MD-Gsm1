using System.Security.Cryptography;
using MDGsm.IdentityAccess.Application;
using Microsoft.Extensions.Configuration;

namespace MDGsm.Infrastructure.IdentityAccess;

/// <summary>
/// HMAC-SHA-256 digest for one-time Product Owner recovery codes. This key is
/// independent of the login/source privacy HMAC key and is never stored in PostgreSQL.
/// </summary>
public sealed class HmacRecoveryCodeDigest : IRecoveryCodeDigest, IDisposable
{
    public const string ConfigurationKey = "IdentityAccess:Recovery:CodeHmacKey";

    private readonly byte[]? _key;
    private bool _disposed;

    public HmacRecoveryCodeDigest(IConfiguration configuration)
    {
        ArgumentNullException.ThrowIfNull(configuration);
        var encoded = configuration[ConfigurationKey];
        if (string.IsNullOrWhiteSpace(encoded))
            return;

        try
        {
            var candidate = Convert.FromBase64String(encoded);
            if (candidate.Length < 32)
            {
                CryptographicOperations.ZeroMemory(candidate);
                return;
            }

            _key = candidate;
        }
        catch (FormatException)
        {
            // Invalid or absent secret means Recovery is unavailable; startup and
            // unrelated IdentityAccess routes remain available and no fallback hash
            // algorithm is selected.
        }
    }

    public bool IsAvailable => !_disposed && _key is { Length: >= 32 };

    public byte[] ComputeCodeDigest(ReadOnlySpan<byte> rawCode)
    {
        if (!IsAvailable || _key is not { Length: >= 32 })
            throw new InvalidOperationException("The dedicated recovery-code HMAC key is unavailable.");

        if (rawCode.Length != 32)
            throw new ArgumentException("Recovery code material must contain exactly 32 bytes.", nameof(rawCode));

        return HMACSHA256.HashData(_key, rawCode);
    }

    public void Dispose()
    {
        if (_disposed) return;
        if (_key is not null)
            CryptographicOperations.ZeroMemory(_key);
        _disposed = true;
    }
}
