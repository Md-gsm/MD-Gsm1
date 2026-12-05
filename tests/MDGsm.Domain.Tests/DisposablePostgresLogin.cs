using System.Security.Cryptography;
using Npgsql;

namespace MDGsm.Domain.Tests;

/// <summary>
/// Creates short-lived PostgreSQL LOGIN credentials for disposable integration tests.
/// The secret is generated in memory, applied with identifier/literal-safe PostgreSQL
/// formatting, and never written to source, logs, or persistent test configuration.
/// </summary>
internal static class DisposablePostgresLogin
{
    public static string CreatePassword() =>
        Convert.ToHexString(RandomNumberGenerator.GetBytes(32));

    public static async Task SetPasswordAsync(
        string adminConnectionString,
        string roleName,
        string password)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(roleName);
        ArgumentException.ThrowIfNullOrWhiteSpace(password);

        await using var connection = new NpgsqlConnection(adminConnectionString);
        await connection.OpenAsync();

        string alterRoleSql;
        await using (var build = new NpgsqlCommand(
            "SELECT format('ALTER ROLE %I WITH PASSWORD %L', @role_name, @password);",
            connection))
        {
            build.Parameters.AddWithValue("role_name", roleName);
            build.Parameters.AddWithValue("password", password);
            alterRoleSql = (string)(await build.ExecuteScalarAsync())!;
        }

        await using var alter = new NpgsqlCommand(alterRoleSql, connection);
        await alter.ExecuteNonQueryAsync();
    }

    public static string WithUser(
        string adminConnectionString,
        string username,
        string password) =>
        new NpgsqlConnectionStringBuilder(adminConnectionString)
        {
            Username = username,
            Password = password,
            IncludeErrorDetail = false
        }.ConnectionString;
}
