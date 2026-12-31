using System.Globalization;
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
        var nonImplemented = reserved.Concat(proposed).ToArray();

        // A proposal is deliberately not a reservation, but it is also not an
        // implemented migration. Keep it out of the implemented-file comparison
        // without allowing it to satisfy the reserved-gap check below.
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
                !row.Status.StartsWith("PROPOSED", StringComparison.Ordinal))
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
    public void Accounting_0063_reservation_is_WG0_owned_and_has_no_SQL_until_implementation_authorization()
    {
        var root = FindRepositoryRoot();
        var registry = File.ReadAllText(Path.Combine(root, "docs", "data", "MIGRATION_SEQUENCE_REGISTRY_FA.md"));
        var row = Regex.Match(registry,
            @"^\|\s*0063\s*\|\s*(?<path>[^|]+)\|\s*(?<owner>[^|]+)\|\s*(?<status>[^|]+)\|(?<scope>.*)$",
            RegexOptions.Multiline);

        Assert.True(row.Success, "WG-0 must register the exact 0063 reservation row.");
        Assert.Contains("database/migrations/0063_accounting_coa_canonical_evidence_completion.sql", row.Groups["path"].Value, StringComparison.Ordinal);
        Assert.Contains("Accounting", row.Groups["owner"].Value, StringComparison.Ordinal);
        Assert.Contains("WG-0", row.Groups["owner"].Value, StringComparison.Ordinal);
        Assert.Contains("RESERVED", row.Groups["status"].Value, StringComparison.Ordinal);
        Assert.Contains("SQL NOT AUTHORIZED", row.Groups["status"].Value, StringComparison.Ordinal);
        Assert.Contains("Issue #327", row.Groups["status"].Value, StringComparison.Ordinal);
        Assert.Contains("0062", row.Groups["scope"].Value, StringComparison.Ordinal);

        var sqlPath = Path.Combine(root, "database", "migrations", "0063_accounting_coa_canonical_evidence_completion.sql");
        Assert.False(File.Exists(sqlPath), "A reserved slot must not contain implementation SQL before separate authorization.");
        Assert.True(File.Exists(Path.Combine(root, "docs", "modules", "accounting", "MDG-ACC-COA-CANONICAL-EVIDENCE-0063-RESERVATION-001_v0.1.md")));
    }

    private static string FindRepositoryRoot()
    {
        var directory = new DirectoryInfo(AppContext.BaseDirectory);
        while (directory is not null && !File.Exists(Path.Combine(directory.FullName, "MDGsm.sln")))
            directory = directory.Parent;
        return directory?.FullName ?? throw new InvalidOperationException("MDGsm.sln was not found above the test output directory.");
    }
}
