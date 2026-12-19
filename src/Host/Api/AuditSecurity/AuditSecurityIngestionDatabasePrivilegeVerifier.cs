using MDGsm.AuditSecurity.Contracts;
using Microsoft.Extensions.Hosting;
using Npgsql;

namespace MDGsm.Api.AuditSecurity;

/// <summary>
/// Verifies the central ingestion database identity and its exact append-only Ledger/ACK
/// privileges before the API starts accepting requests. This service is registered only when
/// AuditSecurity ingestion is explicitly enabled.
/// </summary>
public sealed class AuditSecurityIngestionDatabasePrivilegeVerifier(
    NpgsqlDataSource dataSource,
    string schemaName,
    string expectedDatabaseName,
    ILogger<AuditSecurityIngestionDatabasePrivilegeVerifier> logger) : IHostedService
{
    public async Task StartAsync(CancellationToken cancellationToken)
    {
        await VerifyAsync(cancellationToken);
        logger.LogInformation(
            "AuditSecurity ingestion database identity and least-privilege preflight passed. Login={Login}; Schema={Schema}.",
            AuditEventIngestionIdentity.PostgreSqlLogin,
            schemaName);
    }

    public Task StopAsync(CancellationToken cancellationToken) => Task.CompletedTask;

    public async Task VerifyAsync(CancellationToken cancellationToken = default)
    {
        await using var connection = await dataSource.OpenConnectionAsync(cancellationToken);
        await using var command = new NpgsqlCommand(
            """
            WITH required_relations AS
            (
                SELECT relation_name,
                       to_regclass(format('%I.%I', @schema_name, relation_name)) AS relation_oid
                FROM (VALUES
                    ('stream_heads'::text),
                    ('events'::text),
                    ('acknowledgements'::text)
                ) AS required(relation_name)
            )
            SELECT
                session_user::text = @expected_login
                AND current_user::text = @expected_login
                AND current_database() = @expected_database
                AND login_role.rolcanlogin
                AND NOT login_role.rolsuper
                AND NOT login_role.rolcreatedb
                AND NOT login_role.rolcreaterole
                AND NOT login_role.rolreplication
                AND NOT login_role.rolbypassrls
                AND login_role.rolinherit
                AND has_database_privilege(session_user, current_database(), 'CONNECT')
                AND NOT has_database_privilege(session_user, current_database(), 'CREATE')
                AND has_schema_privilege(session_user, @schema_name, 'USAGE')
                AND NOT has_schema_privilege(session_user, @schema_name, 'CREATE')
                AND (SELECT count(*) FROM required_relations WHERE relation_oid IS NOT NULL) = 3
                AND COALESCE(
                    (
                        SELECT bool_and(
                            CASE relation_name
                                WHEN 'stream_heads' THEN
                                    has_table_privilege(session_user, relation_oid, 'SELECT')
                                    AND has_table_privilege(session_user, relation_oid, 'INSERT')
                                    AND has_table_privilege(session_user, relation_oid, 'UPDATE')
                                    AND NOT has_table_privilege(session_user, relation_oid, 'DELETE')
                                    AND NOT has_table_privilege(session_user, relation_oid, 'TRUNCATE')
                                WHEN 'events' THEN
                                    has_table_privilege(session_user, relation_oid, 'SELECT')
                                    AND has_table_privilege(session_user, relation_oid, 'INSERT')
                                    AND NOT has_table_privilege(session_user, relation_oid, 'UPDATE')
                                    AND NOT has_table_privilege(session_user, relation_oid, 'DELETE')
                                    AND NOT has_table_privilege(session_user, relation_oid, 'TRUNCATE')
                                WHEN 'acknowledgements' THEN
                                    has_table_privilege(session_user, relation_oid, 'SELECT')
                                    AND has_table_privilege(session_user, relation_oid, 'INSERT')
                                    AND NOT has_table_privilege(session_user, relation_oid, 'UPDATE')
                                    AND NOT has_table_privilege(session_user, relation_oid, 'DELETE')
                                    AND NOT has_table_privilege(session_user, relation_oid, 'TRUNCATE')
                                ELSE false
                            END
                        )
                        FROM required_relations
                        WHERE relation_oid IS NOT NULL
                    ),
                    false)
                AND (
                    SELECT count(*) = 1
                    FROM pg_auth_members membership
                    WHERE membership.member = login_role.oid
                )
                AND EXISTS
                (
                    SELECT 1
                    FROM pg_auth_members membership
                    JOIN pg_roles acl_role ON acl_role.oid = membership.roleid
                    WHERE membership.member = login_role.oid
                      AND acl_role.rolname::text = @expected_acl_role
                      AND NOT membership.admin_option
                      AND membership.inherit_option
                      AND membership.set_option
                      AND NOT acl_role.rolcanlogin
                      AND NOT acl_role.rolsuper
                      AND NOT acl_role.rolcreatedb
                      AND NOT acl_role.rolcreaterole
                      AND NOT acl_role.rolreplication
                      AND NOT acl_role.rolbypassrls
                      AND NOT acl_role.rolinherit
                )
            FROM pg_roles login_role
            WHERE login_role.rolname::text = @expected_login;
            """,
            connection);
        command.Parameters.AddWithValue("schema_name", schemaName);
        command.Parameters.AddWithValue("expected_login", AuditEventIngestionIdentity.PostgreSqlLogin);
        command.Parameters.AddWithValue("expected_acl_role", AuditEventIngestionIdentity.PostgreSqlAclRole);
        command.Parameters.AddWithValue("expected_database", expectedDatabaseName);

        var valid = await command.ExecuteScalarAsync(cancellationToken) as bool? ?? false;
        if (!valid)
        {
            throw new InvalidOperationException(
                "AuditSecurity ingestion refused to start because its PostgreSQL login, ACL membership, schema, or append-only table privileges do not match the required least-privilege contract.");
        }
    }
}
