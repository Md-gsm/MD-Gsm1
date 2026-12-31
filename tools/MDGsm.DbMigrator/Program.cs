using MDGsm.Infrastructure.Persistence;
using Npgsql;

if (args.Any(argument => argument is "--help" or "-h"))
{
    Console.WriteLine("MD-Gsm database migrator");
    Console.WriteLine("Reads ConnectionStrings__MDGsmDatabase, MDGSM_MIGRATION_LOGIN_ROLE and MDGSM_MIGRATION_OWNER_ROLE from the process environment.");
    Console.WriteLine("By default, the target database must contain the PostgreSQL comment marker MDGSM_DISPOSABLE_TEST_DB.");
    Console.WriteLine("Unmarked deployment databases skip migrations explicitly marked DISPOSABLE_ONLY; later migrations cannot cross that boundary.");
    Console.WriteLine("Use --allow-unmarked-database only for an explicitly approved deployment operation.");
    Console.WriteLine("It additionally requires MDGSM_UNMARKED_DB_CONFIRMATION=APPLY-TO-NON-DISPOSABLE-DATABASE in the process environment.");
    return 0;
}

var unknownArguments = args.Where(argument => argument != "--allow-unmarked-database").ToArray();
if (unknownArguments.Length > 0)
{
    Console.Error.WriteLine($"Unsupported argument(s): {string.Join(", ", unknownArguments)}");
    return 2;
}

var connectionString = Environment.GetEnvironmentVariable("ConnectionStrings__MDGsmDatabase");
if (string.IsNullOrWhiteSpace(connectionString))
{
    Console.Error.WriteLine("FAIL: ConnectionStrings__MDGsmDatabase is not configured in the process environment.");
    return 2;
}

var migrationLoginRole = Environment.GetEnvironmentVariable("MDGSM_MIGRATION_LOGIN_ROLE");
var schemaOwnerRole = Environment.GetEnvironmentVariable("MDGSM_MIGRATION_OWNER_ROLE");
if (string.IsNullOrWhiteSpace(migrationLoginRole) || string.IsNullOrWhiteSpace(schemaOwnerRole))
{
    Console.Error.WriteLine("FAIL: dedicated migration LOGIN and NOLOGIN schema-owner role names must be configured in the process environment.");
    return 2;
}

var allowUnmarkedDatabase = args.Contains("--allow-unmarked-database", StringComparer.Ordinal);
if (allowUnmarkedDatabase && Environment.GetEnvironmentVariable("MDGSM_UNMARKED_DB_CONFIRMATION") != "APPLY-TO-NON-DISPOSABLE-DATABASE")
{
    Console.Error.WriteLine("FAIL: --allow-unmarked-database requires MDGSM_UNMARKED_DB_CONFIRMATION=APPLY-TO-NON-DISPOSABLE-DATABASE.");
    return 2;
}
try
{
    var result = await new DatabaseMigrationRunner().ApplyPendingAsync(
        connectionString,
        requireDisposableMarker: !allowUnmarkedDatabase,
        migrationLoginRole: migrationLoginRole,
        schemaOwnerRole: schemaOwnerRole);

    Console.WriteLine(
        $"PASS: migration run completed; database={result.DatabaseName}; sessionLogin={migrationLoginRole}; effectiveOwner={schemaOwnerRole}; " +
        $"newlyApplied={result.NewlyAppliedVersions.Count}; previouslyApplied={result.PreviouslyAppliedCount}; " +
        $"versions={string.Join(",", result.NewlyAppliedVersions)}; skippedDisposableOnly={string.Join(",", result.SkippedDisposableOnlyVersions)}");
    return 0;
}
catch (Exception exception) when (exception is not OperationCanceledException)
{
    var safeMessage = exception is InvalidOperationException ? exception.Message : exception.GetType().Name;
    Console.Error.WriteLine($"FAIL: database migration runner stopped ({exception.GetType().Name}): {safeMessage}. No credentials were logged.");
    return 1;
}
