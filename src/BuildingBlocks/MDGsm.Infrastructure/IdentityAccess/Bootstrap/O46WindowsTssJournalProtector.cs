using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Runtime.Versioning;
using Tpm2Lib;

namespace MDGsm.Infrastructure.IdentityAccess.Bootstrap;

/// <summary>
/// O-46 Journal protector backed by two already-persisted TPM 2.0 objects.
/// It never creates, evicts, clears, replaces or reprovisions TPM handles.
/// Every operation re-reads both Names/Public Areas and compares them with the
/// DPAPI LocalMachine metadata bound to this installation.
/// </summary>
[SupportedOSPlatform("windows")]
internal sealed class O46WindowsTssJournalProtector(
    O46WindowsDpapiTpmAuthProvider authProvider) : IO46JournalProtector
{
    private const int EnvelopeVersion = 2;
    private const int DekBytes = 32;
    private const int NonceBytes = 12;
    private const int TagBytes = 16;
    private const int MaximumPlaintextBytes = 2 * 1024 * 1024;
    private const int MaximumAssociatedDataBytes = 4096;
    private const int MaximumEnvelopeBytes = 4 * 1024 * 1024;

    private const string EncryptionAlgorithm = "AES-256-GCM";
    private const string KeyWrapAlgorithm = "TPM2-RSA-OAEP-SHA256";
    private const string SignatureAlgorithm = "TPM2-ECDSA-P256-SHA256";

    private const ObjectAttr SigningAttributes =
        ObjectAttr.FixedTPM |
        ObjectAttr.FixedParent |
        ObjectAttr.SensitiveDataOrigin |
        ObjectAttr.UserWithAuth |
        ObjectAttr.NoDA |
        ObjectAttr.Sign;

    private const ObjectAttr WrappingAttributes =
        ObjectAttr.FixedTPM |
        ObjectAttr.FixedParent |
        ObjectAttr.SensitiveDataOrigin |
        ObjectAttr.UserWithAuth |
        ObjectAttr.NoDA |
        ObjectAttr.Decrypt;

    private static readonly JsonSerializerOptions SerializerOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow,
        MaxDepth = 8
    };

    private readonly O46WindowsDpapiTpmAuthProvider _authProvider =
        authProvider ?? throw new ArgumentNullException(nameof(authProvider));

    public byte[] Protect(ReadOnlySpan<byte> plaintext, ReadOnlySpan<byte> associatedData)
    {
        EnsureWindows();
        ValidateLengths(plaintext.Length, associatedData.Length);

        using var metadata = _authProvider.LoadMetadata();
        using var session = OpenExistingObjects(metadata);

        var dek = RandomNumberGenerator.GetBytes(DekBytes);
        var nonce = RandomNumberGenerator.GetBytes(NonceBytes);
        var tag = new byte[TagBytes];
        var ciphertext = new byte[plaintext.Length];
        byte[]? wrappedDek = null;
        byte[]? headerBytes = null;
        byte[]? signatureR = null;
        byte[]? signatureS = null;
        byte[]? associatedDataCopy = null;
        byte[]? result = null;

        try
        {
            using (var aes = new AesGcm(dek, TagBytes))
                aes.Encrypt(nonce, plaintext, ciphertext, tag, associatedData);

            wrappedDek = session.Tpm.RsaEncrypt(
                session.WrappingHandle,
                dek,
                new SchemeOaep(TpmAlgId.Sha256),
                null);

            if (wrappedDek.Length != session.WrappingKeySizeBytes)
                throw new CryptographicException("The TPM RSA-OAEP result has an unexpected ciphertext length.");

            associatedDataCopy = associatedData.ToArray();
            var header = new O46TpmJournalHeader(
                EnvelopeVersion,
                O46TpmPersistentObjectMetadata.SigningPersistentHandle,
                O46TpmPersistentObjectMetadata.WrappingPersistentHandle,
                Convert.ToHexString(session.SigningName),
                Convert.ToHexString(session.WrappingName),
                EncryptionAlgorithm,
                KeyWrapAlgorithm,
                SignatureAlgorithm,
                nonce,
                tag,
                wrappedDek,
                associatedDataCopy,
                ciphertext);

            headerBytes = JsonSerializer.SerializeToUtf8Bytes(header, SerializerOptions);
            var digest = TpmHash.FromData(TpmAlgId.Sha256, headerBytes);
            var signature = session.Tpm.Sign(
                session.SigningHandle,
                digest,
                new SchemeEcdsa(TpmAlgId.Sha256),
                TpmHashCheck.Null()) as SignatureEcdsa
                ?? throw new CryptographicException("The TPM did not return an ECDSA signature.");

            if (signature.hash != TpmAlgId.Sha256 ||
                signature.signatureR is not { Length: > 0 and <= 32 } ||
                signature.signatureS is not { Length: > 0 and <= 32 })
            {
                throw new CryptographicException("The TPM ECDSA signature does not match the fixed P-256/SHA-256 contract.");
            }

            signatureR = signature.signatureR.ToArray();
            signatureS = signature.signatureS.ToArray();
            result = JsonSerializer.SerializeToUtf8Bytes(
                new O46TpmJournalEnvelope(header, signatureR, signatureS),
                SerializerOptions);

            if (result.Length > MaximumEnvelopeBytes)
                throw new CryptographicException("The TPM-protected O-46 Journal envelope exceeds the fixed maximum length.");

            return result;
        }
        catch
        {
            if (result is not null)
                CryptographicOperations.ZeroMemory(result);
            throw;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(dek);
            CryptographicOperations.ZeroMemory(nonce);
            CryptographicOperations.ZeroMemory(tag);
            CryptographicOperations.ZeroMemory(ciphertext);
            if (wrappedDek is not null) CryptographicOperations.ZeroMemory(wrappedDek);
            if (headerBytes is not null) CryptographicOperations.ZeroMemory(headerBytes);
            if (signatureR is not null) CryptographicOperations.ZeroMemory(signatureR);
            if (signatureS is not null) CryptographicOperations.ZeroMemory(signatureS);
            if (associatedDataCopy is not null) CryptographicOperations.ZeroMemory(associatedDataCopy);
        }
    }

    public byte[] Unprotect(
        ReadOnlySpan<byte> protectedEnvelope,
        ReadOnlySpan<byte> expectedAssociatedData)
    {
        EnsureWindows();
        if (protectedEnvelope.Length is < 128 or > MaximumEnvelopeBytes)
            throw new InvalidDataException("The O-46 TPM-protected Journal envelope length is invalid.");
        if (expectedAssociatedData.Length is < 1 or > MaximumAssociatedDataBytes)
            throw new ArgumentOutOfRangeException(nameof(expectedAssociatedData));

        O46TpmJournalEnvelope envelope;
        try
        {
            envelope = JsonSerializer.Deserialize<O46TpmJournalEnvelope>(
                protectedEnvelope, SerializerOptions)
                ?? throw new InvalidDataException("The O-46 TPM-protected Journal envelope is empty.");
        }
        catch (JsonException exception)
        {
            throw new InvalidDataException("The O-46 TPM-protected Journal envelope is malformed.", exception);
        }

        var header = envelope.Header
            ?? throw new InvalidDataException("The O-46 TPM-protected Journal header is missing.");
        var signatureR = envelope.SignatureR;
        var signatureS = envelope.SignatureS;

        byte[]? signedHeader = null;
        byte[]? dek = null;
        byte[]? plaintext = null;
        try
        {
            ValidateHeader(header, expectedAssociatedData.Length, signatureR, signatureS);

            if (!CryptographicOperations.FixedTimeEquals(
                    header.AssociatedData, expectedAssociatedData))
            {
                throw new CryptographicException("The O-46 TPM Journal associated-data binding does not match.");
            }

            using var metadata = _authProvider.LoadMetadata();
            using var session = OpenExistingObjects(metadata);

            if (!string.Equals(
                    header.SigningName,
                    Convert.ToHexString(session.SigningName),
                    StringComparison.Ordinal) ||
                !string.Equals(
                    header.WrappingName,
                    Convert.ToHexString(session.WrappingName),
                    StringComparison.Ordinal))
            {
                throw new CryptographicException(
                    "The O-46 Journal envelope is bound to a different TPM persistent object Name.");
            }

            signedHeader = JsonSerializer.SerializeToUtf8Bytes(header, SerializerOptions);
            var signature = new SignatureEcdsa(
                TpmAlgId.Sha256,
                signatureR,
                signatureS);

            if (!session.SigningPublic.VerifySignatureOverData(signedHeader, signature))
                throw new CryptographicException("The O-46 TPM Journal ECDSA signature is invalid.");

            // TPM authorization occurs only after the immutable full Name and
            // Public Area bindings and the signed header have been verified.
            dek = session.Tpm.RsaDecrypt(
                session.WrappingHandle,
                header.WrappedDek,
                new SchemeOaep(TpmAlgId.Sha256),
                null);

            if (dek.Length != DekBytes)
                throw new CryptographicException("The O-46 TPM-wrapped AES key has an invalid size.");

            plaintext = new byte[header.Ciphertext.Length];
            using (var aes = new AesGcm(dek, TagBytes))
            {
                aes.Decrypt(
                    header.Nonce,
                    header.Ciphertext,
                    header.Tag,
                    plaintext,
                    expectedAssociatedData);
            }

            var result = plaintext;
            plaintext = null;
            return result;
        }
        finally
        {
            if (signedHeader is not null) CryptographicOperations.ZeroMemory(signedHeader);
            if (dek is not null) CryptographicOperations.ZeroMemory(dek);
            if (plaintext is not null) CryptographicOperations.ZeroMemory(plaintext);
            if (signatureR is not null) CryptographicOperations.ZeroMemory(signatureR);
            if (signatureS is not null) CryptographicOperations.ZeroMemory(signatureS);
            ClearHeader(header);
        }
    }

    private static TpmSession OpenExistingObjects(O46TpmPersistentObjectMetadata metadata)
    {
        ArgumentNullException.ThrowIfNull(metadata);
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("O-46 TPM Persistent Objects require Windows TBS.");

        var signingAuth = metadata.CopySigningAuthValue();
        var wrappingAuth = metadata.CopyWrappingAuthValue();
        TbsDevice? device = new();
        Tpm2? tpm = null;
        TpmHandle? signingHandle = null;
        TpmHandle? wrappingHandle = null;

        try
        {
            device.Connect();
            tpm = new Tpm2(device);
            device = null; // Tpm2 owns the TBS device after construction.

            // Persistent() expects the 24-bit handle index, not the complete
            // TPM handle value. Unknown or absent handles are never created.
            signingHandle = TpmHandle.Persistent(
                O46TpmPersistentObjectMetadata.SigningPersistentHandle & 0x00FFFFFFu);
            wrappingHandle = TpmHandle.Persistent(
                O46TpmPersistentObjectMetadata.WrappingPersistentHandle & 0x00FFFFFFu);

            var signingPublic = tpm.ReadPublic(
                signingHandle, out var actualSigningName, out var signingQualifiedName);
            try
            {
                if (!CryptographicOperations.FixedTimeEquals(actualSigningName, metadata.SigningName))
                    throw new CryptographicException("The existing O-46 signing object TPM Name does not match the installation metadata.");
                ValidateSigningPublicArea(signingPublic);
                signingHandle.SetName(actualSigningName);
            }
            finally
            {
                CryptographicOperations.ZeroMemory(actualSigningName);
                CryptographicOperations.ZeroMemory(signingQualifiedName);
            }

            var wrappingPublic = tpm.ReadPublic(
                wrappingHandle, out var actualWrappingName, out var wrappingQualifiedName);
            try
            {
                if (!CryptographicOperations.FixedTimeEquals(actualWrappingName, metadata.WrappingName))
                    throw new CryptographicException("The existing O-46 wrapping object TPM Name does not match the installation metadata.");
                ValidateWrappingPublicArea(wrappingPublic);
                wrappingHandle.SetName(actualWrappingName);
            }
            finally
            {
                CryptographicOperations.ZeroMemory(actualWrappingName);
                CryptographicOperations.ZeroMemory(wrappingQualifiedName);
            }

            signingHandle.SetAuth(signingAuth);
            wrappingHandle.SetAuth(wrappingAuth);

            var session = new TpmSession(
                tpm,
                signingHandle,
                wrappingHandle,
                signingPublic,
                wrappingPublic);

            tpm = null;
            signingHandle = null;
            wrappingHandle = null;
            return session;
        }
        catch
        {
            ClearHandleAuth(signingHandle);
            ClearHandleAuth(wrappingHandle);
            tpm?.Dispose();
            device?.Dispose();
            throw;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(signingAuth);
            CryptographicOperations.ZeroMemory(wrappingAuth);
        }
    }

    private static void ValidateSigningPublicArea(TpmPublic publicArea)
    {
        ArgumentNullException.ThrowIfNull(publicArea);
        if (publicArea.type != TpmAlgId.Ecc ||
            publicArea.nameAlg != TpmAlgId.Sha256 ||
            publicArea.objectAttributes != SigningAttributes ||
            publicArea.parameters is not EccParms ecc ||
            ecc.curveID != (EccCurve)0x0003 ||
            ecc.scheme is not SchemeEcdsa scheme ||
            scheme.hashAlg != TpmAlgId.Sha256 ||
            publicArea.unique is not EccPoint point ||
            point.x is not { Length: 32 } ||
            point.y is not { Length: 32 })
        {
            throw new CryptographicException(
                "The existing O-46 signing TPM object differs from the exact ECDSA P-256/SHA-256 public contract.");
        }
    }

    private static void ValidateWrappingPublicArea(TpmPublic publicArea)
    {
        ArgumentNullException.ThrowIfNull(publicArea);
        if (publicArea.type != TpmAlgId.Rsa ||
            publicArea.nameAlg != TpmAlgId.Sha256 ||
            publicArea.objectAttributes != WrappingAttributes ||
            publicArea.parameters is not RsaParms rsa ||
            rsa.keyBits < 3072 ||
            (rsa.exponent != 0 && rsa.exponent != 65537) ||
            rsa.scheme is not SchemeOaep scheme ||
            scheme.hashAlg != TpmAlgId.Sha256 ||
            publicArea.unique is not Tpm2bPublicKeyRsa modulus ||
            modulus.buffer is null ||
            modulus.buffer.Length != rsa.keyBits / 8)
        {
            throw new CryptographicException(
                "The existing O-46 wrapping TPM object differs from the exact RSA-OAEP-SHA256 public contract.");
        }
    }

    private static void ClearHandleAuth(TpmHandle? handle)
    {
        if (handle is null)
            return;
        var auth = handle.Auth;
        if (auth is not null)
            CryptographicOperations.ZeroMemory(auth);
        handle.SetAuth(new AuthValue());
    }

    private static void ValidateHeader(
        O46TpmJournalHeader header,
        int expectedAssociatedDataLength,
        byte[]? signatureR,
        byte[]? signatureS)
    {
        if (header.Version != EnvelopeVersion ||
            header.SigningHandle != O46TpmPersistentObjectMetadata.SigningPersistentHandle ||
            header.WrappingHandle != O46TpmPersistentObjectMetadata.WrappingPersistentHandle ||
            !string.Equals(header.EncryptionAlgorithm, EncryptionAlgorithm, StringComparison.Ordinal) ||
            !string.Equals(header.KeyWrapAlgorithm, KeyWrapAlgorithm, StringComparison.Ordinal) ||
            !string.Equals(header.SignatureAlgorithm, SignatureAlgorithm, StringComparison.Ordinal) ||
            string.IsNullOrWhiteSpace(header.SigningName) ||
            string.IsNullOrWhiteSpace(header.WrappingName) ||
            header.Nonce is not { Length: NonceBytes } ||
            header.Tag is not { Length: TagBytes } ||
            header.WrappedDek is not { Length: >= 384 and <= 512 } ||
            header.AssociatedData is null ||
            header.AssociatedData.Length != expectedAssociatedDataLength ||
            header.Ciphertext is null ||
            header.Ciphertext.Length > MaximumPlaintextBytes ||
            signatureR is not { Length: > 0 and <= 32 } ||
            signatureS is not { Length: > 0 and <= 32 })
        {
            throw new InvalidDataException("The O-46 TPM Journal header or ECDSA signature does not match the fixed v2 envelope.");
        }

        ValidateNameHex(header.SigningName);
        ValidateNameHex(header.WrappingName);
    }

    private static void ValidateNameHex(string name)
    {
        if (name.Length != O46TpmPersistentObjectMetadata.TpmSha256NameLength * 2)
            throw new InvalidDataException("The O-46 TPM Journal contains a Name with an invalid encoded length.");

        byte[] decoded;
        try { decoded = Convert.FromHexString(name); }
        catch (FormatException exception)
        {
            throw new InvalidDataException("The O-46 TPM Journal contains a malformed TPM Name.", exception);
        }

        try
        {
            if (decoded.Length != O46TpmPersistentObjectMetadata.TpmSha256NameLength ||
                decoded[0] != 0x00 || decoded[1] != 0x0B)
                throw new InvalidDataException("The O-46 TPM Journal contains a non-SHA256 TPM Name.");
        }
        finally { CryptographicOperations.ZeroMemory(decoded); }
    }

    private static void ValidateLengths(int plaintextLength, int associatedDataLength)
    {
        if (plaintextLength is < 1 or > MaximumPlaintextBytes ||
            associatedDataLength is < 1 or > MaximumAssociatedDataBytes)
        {
            throw new ArgumentOutOfRangeException(
                nameof(plaintextLength), "The O-46 Journal payload or associated-data length is outside the fixed v2 limits.");
        }
    }

    private static void ClearHeader(O46TpmJournalHeader header)
    {
        if (header.Nonce is not null) CryptographicOperations.ZeroMemory(header.Nonce);
        if (header.Tag is not null) CryptographicOperations.ZeroMemory(header.Tag);
        if (header.WrappedDek is not null) CryptographicOperations.ZeroMemory(header.WrappedDek);
        if (header.AssociatedData is not null) CryptographicOperations.ZeroMemory(header.AssociatedData);
        if (header.Ciphertext is not null) CryptographicOperations.ZeroMemory(header.Ciphertext);
    }

    private static void EnsureWindows()
    {
        if (!OperatingSystem.IsWindows())
            throw new PlatformNotSupportedException("O-46 TPM Journal protection requires Windows TBS and TPM 2.0.");
    }

    private sealed class TpmSession : IDisposable
    {
        private Tpm2? _tpm;
        private TpmHandle? _signingHandle;
        private TpmHandle? _wrappingHandle;

        public TpmSession(
            Tpm2 tpm,
            TpmHandle signingHandle,
            TpmHandle wrappingHandle,
            TpmPublic signingPublic,
            TpmPublic wrappingPublic)
        {
            _tpm = tpm;
            _signingHandle = signingHandle;
            _wrappingHandle = wrappingHandle;
            SigningPublic = signingPublic;
            WrappingPublic = wrappingPublic;
            SigningName = signingHandle.GetName().ToArray();
            WrappingName = wrappingHandle.GetName().ToArray();
        }

        public Tpm2 Tpm => _tpm ?? throw new ObjectDisposedException(nameof(TpmSession));
        public TpmHandle SigningHandle => _signingHandle ?? throw new ObjectDisposedException(nameof(TpmSession));
        public TpmHandle WrappingHandle => _wrappingHandle ?? throw new ObjectDisposedException(nameof(TpmSession));
        public TpmPublic SigningPublic { get; }
        public TpmPublic WrappingPublic { get; }
        public byte[] SigningName { get; }
        public byte[] WrappingName { get; }
        public int WrappingKeySizeBytes =>
            ((RsaParms)WrappingPublic.parameters).keyBits / 8;

        public void Dispose()
        {
            var signing = Interlocked.Exchange(ref _signingHandle, null);
            var wrapping = Interlocked.Exchange(ref _wrappingHandle, null);
            var tpm = Interlocked.Exchange(ref _tpm, null);
            ClearHandleAuth(signing);
            ClearHandleAuth(wrapping);
            if (SigningName is not null) CryptographicOperations.ZeroMemory(SigningName);
            if (WrappingName is not null) CryptographicOperations.ZeroMemory(WrappingName);
            tpm?.Dispose();
        }
    }

    private sealed record O46TpmJournalHeader(
        int Version,
        uint SigningHandle,
        uint WrappingHandle,
        string SigningName,
        string WrappingName,
        string EncryptionAlgorithm,
        string KeyWrapAlgorithm,
        string SignatureAlgorithm,
        byte[] Nonce,
        byte[] Tag,
        byte[] WrappedDek,
        byte[] AssociatedData,
        byte[] Ciphertext);

    private sealed record O46TpmJournalEnvelope(
        O46TpmJournalHeader Header,
        byte[] SignatureR,
        byte[] SignatureS);
}
