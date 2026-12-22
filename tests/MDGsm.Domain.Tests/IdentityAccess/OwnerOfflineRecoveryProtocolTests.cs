using System.Security.Cryptography;
using System.Text;
using MDGsm.IdentityAccess.Contracts;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

public sealed class OwnerOfflineRecoveryProtocolTests
{
    [Fact]
    public void Owner_key_is_random_256_bit_and_only_the_decoded_secret_is_verifiable()
    {
        var first = OwnerOfflineRecoveryProtocol.GenerateOwnerRecoveryKey();
        var second = OwnerOfflineRecoveryProtocol.GenerateOwnerRecoveryKey();

        Assert.StartsWith(OwnerOfflineRecoveryProtocol.OwnerKeyPrefix, first, StringComparison.Ordinal);
        Assert.NotEqual(first, second);
        Assert.True(OwnerOfflineRecoveryProtocol.TryDecodeOwnerRecoveryKey(first, out var raw));
        try
        {
            Assert.Equal(OwnerOfflineRecoveryProtocol.SecretLength, raw.Length);
            var digest = OwnerOfflineRecoveryProtocol.ComputeOwnerRecoveryKeyDigest(raw);
            try
            {
                Assert.Equal(32, digest.Length);
                Assert.Equal(SHA256.HashData(raw), digest);
            }
            finally
            {
                CryptographicOperations.ZeroMemory(digest);
            }
        }
        finally
        {
            CryptographicOperations.ZeroMemory(raw);
        }
    }

    [Theory]
    [InlineData("")]
    [InlineData("MDG-OWNER-KEY-1.")]
    [InlineData("MDG-OWNER-KEY-1.AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=")]
    [InlineData("OWNER-KEY-1.AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA")]
    [InlineData("MDG-OWNER-KEY-1.AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA!")]
    public void Owner_key_decoder_rejects_malformed_or_wrongly_encoded_values(string value)
    {
        Assert.False(OwnerOfflineRecoveryProtocol.TryDecodeOwnerRecoveryKey(value, out var decoded));
        Assert.Empty(decoded);
    }

    [Fact]
    public void Support_program_response_round_trips_through_the_shared_customer_verifier()
    {
        var now = DateTimeOffset.UtcNow;
        var requestId = Guid.CreateVersion7();
        var installationId = Guid.CreateVersion7();
        var accountId = Guid.CreateVersion7();
        var nonce = RandomNumberGenerator.GetBytes(OwnerOfflineRecoveryProtocol.SecretLength);
        using var signer = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        var keyId = "MDG-SUPPORT-2026-A";
        var request = OwnerOfflineRecoveryProtocol.CreateSupportRequest(
            requestId, installationId, accountId, nonce, now, now.AddHours(24));
        var publicKey = Convert.ToBase64String(signer.ExportSubjectPublicKeyInfo());

        try
        {
            var pastedRequest = OwnerOfflineRecoveryProtocol.SupportRequestPrefix +
                " \t" + request[OwnerOfflineRecoveryProtocol.SupportRequestPrefix.Length..] + " ";
            var response = OwnerOfflineRecoveryProtocol.CreateSupportResponse(
                pastedRequest, keyId, "CASE-2026-001", signer, now.AddMinutes(1));

            Assert.True(OwnerOfflineRecoveryProtocol.TryVerifySupportResponse(
                response,
                new Dictionary<string, string>(StringComparer.Ordinal) { [keyId] = publicKey },
                now.AddMinutes(2),
                out var proof));

            Assert.Equal(requestId, proof.RequestId);
            Assert.Equal(installationId, proof.InstallationId);
            Assert.Equal(accountId, proof.AccountId);
            Assert.Equal("CASE-2026-001", proof.CaseId);
            Assert.Equal(keyId, proof.KeyId);
            Assert.Equal(SHA256.HashData(nonce), proof.NonceDigest);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(nonce);
        }
    }

    [Fact]
    public void Support_response_rejects_unknown_signer_and_modified_case_or_payload()
    {
        var now = DateTimeOffset.UtcNow;
        var nonce = RandomNumberGenerator.GetBytes(OwnerOfflineRecoveryProtocol.SecretLength);
        using var signer = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        const string keyId = "SUPPORT-KEY-A";
        var request = OwnerOfflineRecoveryProtocol.CreateSupportRequest(
            Guid.CreateVersion7(), Guid.CreateVersion7(), Guid.CreateVersion7(),
            nonce, now, now.AddHours(2));
        var publicKey = Convert.ToBase64String(signer.ExportSubjectPublicKeyInfo());
        var response = OwnerOfflineRecoveryProtocol.CreateSupportResponse(
            request, keyId, "CASE-123", signer, now.AddMinutes(1));
        var trusted = new Dictionary<string, string>(StringComparer.Ordinal) { [keyId] = publicKey };

        try
        {
            Assert.False(OwnerOfflineRecoveryProtocol.TryVerifySupportResponse(
                response,
                new Dictionary<string, string>(StringComparer.Ordinal) { ["OTHER-KEY"] = publicKey },
                now.AddMinutes(2),
                out _));

            var parts = response.Split('.');
            parts[3] = Encode("CASE-124");
            var alteredCase = string.Join('.', parts);
            Assert.False(OwnerOfflineRecoveryProtocol.TryVerifySupportResponse(
                alteredCase, trusted, now.AddMinutes(2), out _));

            parts = response.Split('.');
            parts[2] = parts[2][..^1] + (parts[2][^1] == 'A' ? "B" : "A");
            var alteredPayload = string.Join('.', parts);
            Assert.False(OwnerOfflineRecoveryProtocol.TryVerifySupportResponse(
                alteredPayload, trusted, now.AddMinutes(2), out _));
        }
        finally
        {
            CryptographicOperations.ZeroMemory(nonce);
        }
    }

    [Fact]
    public void Support_request_and_response_expire_and_cannot_be_verified_after_deadline()
    {
        var issuedAt = DateTimeOffset.UtcNow;
        var nonce = RandomNumberGenerator.GetBytes(OwnerOfflineRecoveryProtocol.SecretLength);
        using var signer = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        const string keyId = "SUPPORT-KEY-A";
        var request = OwnerOfflineRecoveryProtocol.CreateSupportRequest(
            Guid.CreateVersion7(), Guid.CreateVersion7(), Guid.CreateVersion7(),
            nonce, issuedAt, issuedAt.AddHours(24));
        var publicKey = Convert.ToBase64String(signer.ExportSubjectPublicKeyInfo());
        var response = OwnerOfflineRecoveryProtocol.CreateSupportResponse(
            request, keyId, "CASE-123", signer, issuedAt.AddMinutes(1));

        try
        {
            Assert.False(OwnerOfflineRecoveryProtocol.TryVerifySupportResponse(
                response,
                new Dictionary<string, string>(StringComparer.Ordinal) { [keyId] = publicKey },
                issuedAt.AddHours(24).AddSeconds(1),
                out _));
            Assert.Throws<ArgumentException>(() =>
                OwnerOfflineRecoveryProtocol.CreateSupportResponse(
                    request, keyId, "CASE-124", signer, issuedAt.AddHours(24).AddSeconds(1)));
        }
        finally
        {
            CryptographicOperations.ZeroMemory(nonce);
        }
    }

    [Fact]
    public void Support_request_parser_rejects_modified_request_and_non_utc_timestamps()
    {
        var now = DateTimeOffset.UtcNow;
        var nonce = RandomNumberGenerator.GetBytes(OwnerOfflineRecoveryProtocol.SecretLength);
        try
        {
            var request = OwnerOfflineRecoveryProtocol.CreateSupportRequest(
                Guid.CreateVersion7(), Guid.CreateVersion7(), Guid.CreateVersion7(),
                nonce, now, now.AddHours(1));
            Assert.True(OwnerOfflineRecoveryProtocol.TryParseSupportRequest(
                request, now.AddMinutes(1), out var parsed));
            CryptographicOperations.ZeroMemory(parsed.Nonce);

            var changed = request[..^1] + (request[^1] == 'A' ? "B" : "A");
            Assert.False(OwnerOfflineRecoveryProtocol.TryParseSupportRequest(
                changed, now.AddMinutes(1), out _));
            Assert.False(OwnerOfflineRecoveryProtocol.TryParseSupportRequest(
                request, now.ToOffset(TimeSpan.FromHours(1)), out _));
        }
        finally
        {
            CryptographicOperations.ZeroMemory(nonce);
        }
    }

    private static string Encode(string value) =>
        Convert.ToBase64String(Encoding.ASCII.GetBytes(value))
            .TrimEnd('=').Replace('+', '-').Replace('/', '_');
}
