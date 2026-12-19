using MDGsm.AuditSecurity.Contracts;
using Microsoft.Extensions.Hosting;
using Npgsql;

namespace MDGsm.Api.AuditSecurity;

/// <summary>
/// Verifies the exact central ingestion LOGIN and its append-only ledger permissions
/// before the API starts accepting requests. The current model grants direct column-level
/// UPDATE only for the three stream-head fields required by the append transaction.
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
                AND NOT login_role.rolinherit
                AND login_role.rolconnlimit = 4
                AND has_database_privilege(session_user, current_database(), 'CONNECT')
                AND NOT has_database_privilege(session_user, current_database(), 'CREATE')
                AND has_schema_privilege(session_user, @schema_name, 'USAGE')
                AND NOT has_schema_privilege(session_user, @schema_name, 'CREATE')
                AND COALESCE(NOT has_schema_privilege(session_user, 'organization', 'USAGE'), false)
                AND COALESCE(NOT has_schema_privilege(session_user, 'organization', 'CREATE'), false)
                AND (
                    SELECT count(*) = 0
                    FROM pg_catalog.pg_auth_members membership
                    WHERE membership.member = login_role.oid
                )
                AND (SELECT count(*) FROM required_relations WHERE relation_oid IS NOT NULL) = 3
                AND COALESCE(
                    (
                        SELECT bool_and(
                            CASE relation_name
                                WHEN 'stream_heads' THEN
                                    has_table_privilege(session_user, relation_oid, 'SELECT')
                                    AND has_table_privilege(session_user, relation_oid, 'INSERT')
                                    AND NOT has_table_privilege(session_user, relation_oid, 'UPDATE')
                                    AND NOT has_table_privilege(session_user, relation_oid, 'DELETE')
                                    AND NOT has_table_privilege(session_user, relation_oid, 'TRUNCATE')
                                    AND has_column_privilege(session_user, relation_oid, 'last_sequence', 'UPDATE')
                                    AND has_column_privilege(session_user, relation_oid, 'head_hash', 'UPDATE')
                                    AND has_column_privilege(session_user, relation_oid, 'updated_at_utc', 'UPDATE')
                                    AND NOT has_column_privilege(session_user, relation_oid, 'audit_stream_id', 'UPDATE')
                                    AND NOT EXISTS
                                    (
                                        SELECT 1
                                        FROM pg_catalog.pg_attribute attribute
                                        WHERE attribute.attrelid = relation_oid
                                          AND attribute.attnum > 0
                                          AND NOT attribute.attisdropped
                                          AND attribute.attname NOT IN ('last_sequence', 'head_hash', 'updated_at_utc')
                                          AND has_column_privilege(
                                              session_user, attribute.attrelid, attribute.attname, 'UPDATE')
                                    )
                                WHEN 'events' THEN
                                    has_table_privilege(session_user, relation_oid, 'SELECT')
                                    AND has_table_privilege(session_user, relation_oid, 'INSERT')
                                    AND NOT has_table_privilege(session_user, relation_oid, 'UPDATE')
                                    AND NOT has_table_privilege(session_user, relation_oid, 'DELETE')
                                    AND NOT has_table_privilege(session_user, relation_oid, 'TRUNCATE')
                                    AND NOT EXISTS
                                    (
                                        SELECT 1
                                        FROM pg_catalog.pg_attribute attribute
                                        WHERE attribute.attrelid = relation_oid
                                          AND attribute.attnum > 0
                                          AND NOT attribute.attisdropped
                                          AND has_column_privilege(
                                              session_user, attribute.attrelid, attribute.attname, 'UPDATE')
                                    )
                                WHEN 'acknowledgements' THEN
                                    has_table_privilege(session_user, relation_oid, 'SELECT')
                                    AND has_table_privilege(session_user, relation_oid, 'INSERT')
                                    AND NOT has_table_privilege(session_user, relation_oid, 'UPDATE')
                                    AND NOT has_table_privilege(session_user, relation_oid, 'DELETE')
                                    AND NOT has_table_privilege(session_user, relation_oid, 'TRUNCATE')
                                    AND NOT EXISTS
                                    (
                                        SELECT 1
                                        FROM pg_catalog.pg_attribute attribute
                                        WHERE attribute.attrelid = relation_oid
                                          AND attribute.attnum > 0
                                          AND NOT attribute.attisdropped
                                          AND has_column_privilege(
                                              session_user, attribute.attrelid, attribute.attname, 'UPDATE')
                                    )
                                ELSE false
                            END
                        )
                        FROM required_relations
                        WHERE relation_oid IS NOT NULL
                    ),
                    false)
                AND (
                    SELECT count(*) = 2
                    FROM
                    (
                        SELECT relation.oid AS relation_oid
                        FROM (VALUES
                            ('audit_outbox_events'::text),
                            ('audit_outbox_delivery'::text)
                        ) AS required(relation_name)
                        JOIN pg_catalog.pg_namespace namespace
                          ON namespace.nspname = 'organization'
                        JOIN pg_catalog.pg_class relation
                          ON relation.relnamespace = namespace.oid
                         AND relation.relname = required.relation_name
                         AND relation.relkind = 'r'
                    ) restricted_relations
                )
                AND COALESCE(
                    (
                        SELECT bool_and(
                            NOT has_table_privilege(session_user, restricted_relations.relation_oid, 'SELECT')
                            AND NOT has_table_privilege(session_user, restricted_relations.relation_oid, 'INSERT')
                            AND NOT has_table_privilege(session_user, restricted_relations.relation_oid, 'UPDATE')
                            AND NOT has_table_privilege(session_user, restricted_relations.relation_oid, 'DELETE')
                            AND NOT has_table_privilege(session_user, restricted_relations.relation_oid, 'TRUNCATE')
                            AND NOT has_table_privilege(session_user, restricted_relations.relation_oid, 'REFERENCES')
                            AND NOT has_table_privilege(session_user, restricted_relations.relation_oid, 'TRIGGER')
                        )
                        FROM
                        (
                            SELECT relation.oid AS relation_oid
                            FROM (VALUES
                                ('audit_outbox_events'::text),
                                ('audit_outbox_delivery'::text)
                            ) AS required(relation_name)
                            JOIN pg_catalog.pg_namespace namespace
                              ON namespace.nspname = 'organization'
                            JOIN pg_catalog.pg_class relation
                              ON relation.relnamespace = namespace.oid
                             AND relation.relname = required.relation_name
                             AND relation.relkind = 'r'
                        ) restricted_relations
                    ),
                    false)
            FROM pg_catalog.pg_roles login_role
            WHERE login_role.rolname::text = @expected_login;
            """,
            connection);
        command.Parameters.AddWithValue("schema_name", schemaName);
        command.Parameters.AddWithValue("expected_login", AuditEventIngestionIdentity.PostgreSqlLogin);
        command.Parameters.AddWithValue("expected_database", expectedDatabaseName);

        var valid = await command.ExecuteScalarAsync(cancellationToken) as bool? ?? false;
        if (!valid)
        {
            throw new InvalidOperationException(
                "AuditSecurity ingestion refused to start because its PostgreSQL login, role attributes, schema access, cross-module isolation, or append-only column privileges do not match the required least-privilege contract.");
        }
    }
}
