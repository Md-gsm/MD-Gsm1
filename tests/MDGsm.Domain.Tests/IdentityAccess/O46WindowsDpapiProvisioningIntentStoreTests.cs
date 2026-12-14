using System.Runtime.Versioning;
using System.Security.Cryptography;
using System.Security.Principal;
using MDGsm.Infrastructure.IdentityAccess.Bootstrap;
using Xunit;

namespace MDGsm.Domain.Tests.IdentityAccess;

[SupportedOSPlatform("windows")]
public sealed class O46WindowsDpapiProvisioningIntentStoreTests
{
    private const uint NvAttributes =
        0x00000010u | 0x00000004u | 0x00040000u | 0x02000000u;

    [Fact]
    public void Intent_store_creates_and_recovers_exact_prepared_stage()
    {
        if (!OperatingSystem.IsWindows()) return;

        var installationId = Guid.CreateVersion7();
        var binding = CreateBinding();
        var paths = CreatePaths(installationId);
        try
        {
            using var intent = O46TpmProvisioningIntent.Create(installationId, binding);
            var store = CreateStore(installationId);
            store.Create(intent, binding);

            using var loaded = store.TryLoad(binding);
            Assert.NotNull(loaded);
            Assert.Equal(O46TpmProvisioningStage.Prepared, loaded!.Stage);
            Assert.Equal(intent.ProvisioningId, loaded.ProvisioningId);
            AssertAuthEqual(intent, loaded);
        }
        finally
        {
            Cleanup(paths);
        }
    }

    [Fact]
    public void Pending_atomic_replacement_is_completed_after_restart_without_changing_auth_values()
    {
        if (!OperatingSystem.IsWindows()) return;

        var installationId = Guid.CreateVersion7();
        var binding = CreateBinding();
        var paths = CreatePaths(installationId);
        var signingName = NewName();
        var wrappingName = NewName();
        try
        {
            using var prepared = O46TpmProvisioningIntent.Create(installationId, binding);
            using var next = prepared.BindTransientObjectNames(binding, signingName, wrappingName);
            var store = CreateStore(installationId);
            store.Create(prepared, binding);

            // Simulate process/power loss after the next-state file is flushed
            // but before MoveFileEx atomically publishes it over the current file.
            store.WritePendingReplacementForTesting(next, binding);

            using var recovered = store.TryLoad(binding);
            Assert.NotNull(recovered);
            Assert.Equal(O46TpmProvisioningStage.ObjectsPrepared, recovered!.Stage);
            Assert.Equal(prepared.ProvisioningId, recovered.ProvisioningId);
            Assert.Equal(signingName, recovered.CopySigningName());
            Assert.Equal(wrappingName, recovered.CopyWrappingName());
            AssertAuthEqual(prepared, recovered);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(signingName);
            CryptographicOperations.ZeroMemory(wrappingName);
            Cleanup(paths);
        }
    }

    [Fact]
    public void Intent_store_rejects_non_monotonic_or_different_provisioning_state()
    {
        if (!OperatingSystem.IsWindows()) return;

        var installationId = Guid.CreateVersion7();
        var binding = CreateBinding();
        var paths = CreatePaths(installationId);
        try
        {
            using var first = O46TpmProvisioningIntent.Create(installationId, binding);
            using var unrelated = O46TpmProvisioningIntent.Create(installationId, binding);
            var store = CreateStore(installationId);
            store.Create(first, binding);

            Assert.Throws<CryptographicException>(() =>
                store.Advance(first, unrelated, binding));
        }
        finally
        {
            Cleanup(paths);
        }
    }

    [Fact]
    public void Tampered_intent_blob_fails_closed()
    {
        if (!OperatingSystem.IsWindows()) return;

        var installationId = Guid.CreateVersion7();
        var binding = CreateBinding();
        var paths = CreatePaths(installationId);
        try
        {
            using var intent = O46TpmProvisioningIntent.Create(installationId, binding);
            var store = CreateStore(installationId);
            store.Create(intent, binding);

            var bytes = File.ReadAllBytes(paths.IntentFile);
            try
            {
                bytes[^1] ^= 0x40;
                File.WriteAllBytes(paths.IntentFile, bytes);
            }
            finally
            {
                CryptographicOperations.ZeroMemory(bytes);
            }

            Assert.ThrowsAny<CryptographicException>(() => store.TryLoad(binding));
        }
        finally
        {
            Cleanup(paths);
        }
    }

    [Fact]
    public void Intent_can_only_be_retired_after_metadata_committed_and_final_file_exists()
    {
        if (!OperatingSystem.IsWindows()) return;

        var installationId = Guid.CreateVersion7();
        var binding = CreateBinding();
        var paths = CreatePaths(installationId);
        var signingName = NewName();
        var wrappingName = NewName();
        var nvName = binding.DecodeExpectedName();
        try
        {
            using var prepared = O46TpmProvisioningIntent.Create(installationId, binding);
            var store = CreateStore(installationId);
            store.Create(prepared, binding);

            using var objects = prepared.BindTransientObjectNames(binding, signingName, wrappingName);
            store.Advance(prepared, objects, binding);
            using var signing = objects.Advance(O46TpmProvisioningStage.SigningObjectPersisted, binding);
            store.Advance(objects, signing, binding);
            using var wrapping = signing.Advance(O46TpmProvisioningStage.WrappingObjectPersisted, binding);
            store.Advance(signing, wrapping, binding);
            const ulong rawCounterBaseline = 0x0000000000000065UL;
            using var counter = wrapping.Advance(
                O46TpmProvisioningStage.NvCounterBound, binding, nvName, rawCounterBaseline);
            store.Advance(wrapping, counter, binding);
            Assert.Equal(rawCounterBaseline, counter.NvCounterBaseline);
            using var committed = counter.Advance(O46TpmProvisioningStage.MetadataCommitted, binding);
            store.Advance(counter, committed, binding);

            Assert.Throws<FileNotFoundException>(() =>
                store.Retire(committed.ProvisioningId, binding));

            Directory.CreateDirectory(paths.SecretDirectory);
            File.WriteAllBytes(paths.SecretFile, [0x01, 0x02, 0x03]);
            store.Retire(committed.ProvisioningId, binding);

            Assert.False(Directory.Exists(paths.IntentDirectory));
        }
        finally
        {
            CryptographicOperations.ZeroMemory(signingName);
            CryptographicOperations.ZeroMemory(wrappingName);
            CryptographicOperations.ZeroMemory(nvName);
            Cleanup(paths);
        }
    }

    private static O46WindowsDpapiProvisioningIntentStore CreateStore(Guid installationId)
    {
        using var identity = WindowsIdentity.GetCurrent();
        return new O46WindowsDpapiProvisioningIntentStore(
            installationId,
            identity.User ?? throw new InvalidOperationException("The Windows test identity has no SID."));
    }

    private static O46TpmNvCounterBinding CreateBinding()
    {
        var name = NewName();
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

    private static byte[] NewName()
    {
        var name = new byte[O46TpmPersistentObjectMetadata.TpmSha256NameLength];
        name[0] = 0x00;
        name[1] = 0x0B;
        RandomNumberGenerator.Fill(name.AsSpan(2));
        return name;
    }

    private static void AssertAuthEqual(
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

    private static (string Root, string IntentDirectory, string IntentFile, string SecretDirectory, string SecretFile)
        CreatePaths(Guid installationId)
    {
        var data = Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData);
        var root = Path.Combine(data, "MD-Gsm", "IdentityAccess", "O46", "Provisioning");
        var intentDirectory = Path.Combine(root, installationId.ToString("N"));
        var secrets = Path.Combine(data, "MD-Gsm", "IdentityAccess", "O46", "Secrets", installationId.ToString("N"));
        return (
            root,
            intentDirectory,
            Path.Combine(intentDirectory, "intent.o46"),
            secrets,
            Path.Combine(secrets, "tpm-auth.o46"));
    }

    private static void Cleanup(
        (string Root, string IntentDirectory, string IntentFile, string SecretDirectory, string SecretFile) paths)
    {
        try
        {
            if (Directory.Exists(paths.IntentDirectory))
                Directory.Delete(paths.IntentDirectory, recursive: true);
            if (Directory.Exists(paths.SecretDirectory))
                Directory.Delete(paths.SecretDirectory, recursive: true);
        }
        catch
        {
            // Preserve the test assertion/failure that triggered cleanup.
        }
    }
}
