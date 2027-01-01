using System.Globalization;
using System.Security.Cryptography;
using System.Text.RegularExpressions;
using Xunit;
using MDGsm.Infrastructure.Persistence;
using MDGsm.Persons.Infrastructure;

namespace MDGsm.Domain.Tests.Persons;

public sealed class MigrationResourceTests
{
    [Fact]
    public void Migration_files_match_implemented_registry_rows_and_non_implemented_slots_have_no_sql()
    {
        var root = FindRepositoryRoot();
        var migrationRoot = Path.Combine(root, "database", "migrations");
        var files = Directory.GetFiles(migrationRoot, "*.sql", SearchOption.AllDirectories)
            .Select(file => Path.GetRelativePath(root, file).Replace(Path.DirectorySeparatorChar, '/'))
            .OrderBy(path => path, StringComparer.Ordinal)
            .ToArray();

        Assert.NotEmpty(files);
        var names = files.Select(Path.GetFileName).ToArray();
        Assert.Equal(names.Length, names.Distinct(StringComparer.OrdinalIgnoreCase).Count());

        var parsedFiles = names.Select(name => Regex.Match(name!,
            @"^(?<version>\d{4})_[a-z0-9_]+\.sql$", RegexOptions.IgnoreCase)).ToArray();
        Assert.All(parsedFiles, match => Assert.True(match.Success, $"Invalid migration filename: {match.Value}"));

        var versions = parsedFiles.Select(match => int.Parse(match.Groups["version"].Value, CultureInfo.InvariantCulture))
            .OrderBy(value => value).ToArray();
        Assert.Equal(versions.Length, versions.Distinct().Count());
        Assert.Equal(versions.OrderBy(value => value), versions);

        var registryPath = Path.Combine(root, "docs", "data", "MIGRATION_SEQUENCE_REGISTRY_FA.md");
        var registry = File.ReadAllText(registryPath);
        var rows = Regex.Matches(registry,
                @"^\|\s*(?<version>\d{4})\s*\|\s*(?<path>[^|]+)\|\s*(?<owner>[^|]+)\|\s*(?<status>[^|]+)\|",
                RegexOptions.Multiline)
            .Cast<Match>()
            .Select(match => new
            {
                Version = int.Parse(match.Groups["version"].Value, CultureInfo.InvariantCulture),
                PathCell = match.Groups["path"].Value.Trim(),
                Status = match.Groups["status"].Value.Trim()
            })
            .ToArray();

        Assert.NotEmpty(rows);
        Assert.Equal(rows.Length, rows.Select(row => row.Version).Distinct().Count());

        var tick = ((char)96).ToString();
        var registryFiles = rows
            .Where(row => row.PathCell.StartsWith(tick + "database/migrations/", StringComparison.Ordinal))
            .Select(row => new
            {
                row.Version,
                Path = Regex.Match(row.PathCell, "^" + tick + "(?<path>database/migrations/[^" + tick + "]+[.]sql)" + tick).Groups["path"].Value,
                row.Status
            })
            .ToArray();

        Assert.All(registryFiles, row => Assert.False(string.IsNullOrWhiteSpace(row.Path),
            $"Registry row {row.Version:D4} has an invalid migration path."));

        var reserved = registryFiles
            .Where(row => row.Status.StartsWith("RESERVED", StringComparison.Ordinal))
            .ToArray();
        var proposed = registryFiles
            .Where(row => row.Status.StartsWith("PROPOSED", StringComparison.Ordinal))
            .ToArray();
        var requested = registryFiles
            .Where(row => row.Status.Contains("RESERVATION REQUESTED", StringComparison.Ordinal))
            .ToArray();
        var nonImplemented = reserved.Concat(proposed).Concat(requested).ToArray();

        // A pending reservation request is not an approved reservation, but it
        // is not an implemented migration either. Exclude it from the
        // implemented-file comparison without allowing it to satisfy the
        // reserved-gap check below.
        var reservedVersions = reserved.Select(row => row.Version).ToHashSet();
        if (versions.Length > 0)
        {
            foreach (var missingVersion in Enumerable.Range(1, versions[^1]).Except(versions))
            {
                Assert.Contains(missingVersion, reservedVersions);
            }
        }
        foreach (var row in nonImplemented)
        {
            Assert.Equal(row.Version, int.Parse(Path.GetFileName(row.Path)![..4], CultureInfo.InvariantCulture));
            Assert.False(File.Exists(Path.Combine(root, row.Path)),
                $"Non-implemented migration slot {row.Version:D4} ({row.Status}) must not have a SQL file.");
        }

        var implementedPaths = registryFiles
            .Where(row =>
                !row.Status.StartsWith("RESERVED", StringComparison.Ordinal) &&
                !row.Status.StartsWith("PROPOSED", StringComparison.Ordinal) &&
                !row.Status.Contains("RESERVATION REQUESTED", StringComparison.Ordinal))
            .Select(row => row.Path)
            .OrderBy(path => path, StringComparer.Ordinal)
            .ToArray();

        Assert.Equal(files, implementedPaths);
        Assert.Equal(implementedPaths.Length, implementedPaths.Distinct(StringComparer.OrdinalIgnoreCase).Count());

        // Persons SQL now belongs to its module Infrastructure assembly; platform,
        // IdentityAccess and Finance SQL remain embedded in shared Infrastructure.
        var expectedResources = files
            .Select(file => "MDGsm.Migrations." + Path.GetFileName(file))
            .OrderBy(name => name, StringComparer.Ordinal)
            .ToArray();
        var migrationAssemblies = new[]
        {
            typeof(DatabaseMigrationRunner).Assembly,
            typeof(PersonsInfrastructureAssemblyMarker).Assembly
        }.Distinct();
        var actualResources = migrationAssemblies
            .SelectMany(assembly => assembly.GetManifestResourceNames())
            .Where(name => name.StartsWith("MDGsm.Migrations.", StringComparison.Ordinal))
            .OrderBy(name => name, StringComparer.Ordinal)
            .ToArray();
        var duplicateResources = actualResources.GroupBy(name => name, StringComparer.Ordinal)
            .Where(group => group.Count() > 1)
            .Select(group => $"{group.Key} (x{group.Count()})")
            .ToArray();
        Assert.True(duplicateResources.Length == 0, $"Duplicate migration resource names: {string.Join(", ", duplicateResources)}");
        Assert.True(expectedResources.SequenceEqual(actualResources),
            $"Expected migration resources: {string.Join(", ", expectedResources)}; actual: {string.Join(", ", actualResources)}");
    }

    [Fact]
    public void Migration_0064_is_implemented_as_reference_only_and_preserves_the_owner_approval_boundary()
    {
        var root = FindRepositoryRoot();
        const string migrationPath = "database/migrations/0064_accounting_coa_owner_decision_field_bindings.sql";
        const string contractPath = "docs/modules/accounting/MDG-ACC-COA-OWNER-DECISION-FIELD-BINDING-0064-RESERVATION-001_v0.1.md";
        const string backupPath = "docs/data/backups/MIGRATION_SEQUENCE_REGISTRY_FA_20270101T141200+0330_PRE-0064-APPROVAL-RECONCILIATION.txt";
        const string backupMetadataPath = backupPath + ".meta.md";

        var migrationFullPath = Path.Combine(root, migrationPath);
        Assert.True(File.Exists(migrationFullPath), "The formally reserved Migration 0064 must be implemented in executable SQL.");
        var migration = File.ReadAllText(migrationFullPath);
        Assert.StartsWith("-- MD-Gsm Accounting Migration 0064\n-- MDGSM_EXECUTION_SCOPE: DISPOSABLE_ONLY", migration, StringComparison.Ordinal);
        Assert.Contains("coa_owner_decision_field_bindings", migration, StringComparison.Ordinal);
        Assert.Contains("coa_account_class_vocabulary", migration, StringComparison.Ordinal);
        Assert.Contains("REFERENCE_ONLY", migration, StringComparison.Ordinal);
        Assert.Contains("pg_advisory_xact_lock(hashtext(NEW.account_code),370037)", migration, StringComparison.Ordinal);
        Assert.Contains("OWNER_DECISION_RECORDED", migration, StringComparison.Ordinal);
        Assert.Contains("NO PRODUCTION APPLY", migration, StringComparison.Ordinal);

        var digest = Convert.ToHexString(SHA256.HashData(File.ReadAllBytes(migrationFullPath))).ToLowerInvariant();
        var registryPath = Path.Combine(root, "docs", "data", "MIGRATION_SEQUENCE_REGISTRY_FA.md");
        var registry = File.ReadAllText(registryPath);
        var reservationRows = registry.Split(new[] { "\r\n", "\n" }, StringSplitOptions.None)
            .Where(line => line.StartsWith("| 0064 |", StringComparison.Ordinal))
            .ToArray();

        var row = Assert.Single(reservationRows);
        var columns = row.Split('|');
        Assert.Equal("`" + migrationPath + "`", columns[2].Trim());
        Assert.Contains("VERIFIED_DISPOSABLE", columns[4], StringComparison.Ordinal);
        Assert.Contains("PR #336", columns[5], StringComparison.Ordinal);
        Assert.Contains("PR #337", columns[5], StringComparison.Ordinal);
        Assert.Contains("mrdeljoe4", columns[5], StringComparison.Ordinal);
        Assert.Contains("NO PRODUCTION APPLY", columns[4], StringComparison.Ordinal);
        Assert.DoesNotContain("AUTHORIZED_IN_PR", columns[4], StringComparison.Ordinal);
        Assert.DoesNotContain("SQL NOT AUTHORIZED", columns[4], StringComparison.Ordinal);
        Assert.Contains(digest, row, StringComparison.Ordinal);

        var manifest = File.ReadAllLines(Path.Combine(root, "SHA256SUMS.txt"));
        var manifestEntry = Assert.Single(manifest, line =>
            line.EndsWith("  " + migrationPath, StringComparison.Ordinal));
        Assert.Equal(digest, manifestEntry[..64]);

        var contract = File.ReadAllText(Path.Combine(root, contractPath));
        Assert.Contains("WG-0 APPROVED", contract, StringComparison.Ordinal);
        Assert.Contains("mrdeljoe4", contract, StringComparison.Ordinal);
        Assert.Contains("6582137593", contract, StringComparison.Ordinal);
        Assert.Contains("192d4c89750a67eff846c516157f56e0557efb49", contract, StringComparison.Ordinal);

        var backupFullPath = Path.Combine(root, backupPath);
        var backupMetadataFullPath = Path.Combine(root, backupMetadataPath);
        Assert.True(File.Exists(backupFullPath), "The exact pre-reconciliation registry snapshot must be retained.");
        Assert.True(File.Exists(backupMetadataFullPath), "The registry snapshot must have provenance metadata.");
        var backupMetadata = File.ReadAllText(backupMetadataFullPath);
        Assert.Contains("Source blob SHA: `17dc090a3b3b2c33f190c6011215db3716e973c9`", backupMetadata, StringComparison.Ordinal);
        Assert.Contains("Source SHA-256: `ce316f6395e7c0adc13a99a957caab1440ef911a99241d0cc304dd3061b137b1`", backupMetadata, StringComparison.Ordinal);
    }

    private static string FindRepositoryRoot()
    {
        var directory = new DirectoryInfo(AppContext.BaseDirectory);
        while (directory is not null && !File.Exists(Path.Combine(directory.FullName, "MDGsm.sln")))
            directory = directory.Parent;
        return directory?.FullName ?? throw new InvalidOperationException("MDGsm.sln was not found above the test output directory.");
    }
}
