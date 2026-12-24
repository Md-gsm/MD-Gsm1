using System;
using MDGsm.Infrastructure.Persistence;
using Xunit;

namespace MDGsm.Domain.Tests;

public sealed class DatabaseMigrationRunnerStatementSplitterTests
{
    [Fact]
    public void Splitter_ignores_semicolons_inside_strings_comments_identifiers_and_dollar_quotes()
    {
        const string script = """
            -- semicolon in a comment; must not split
            CREATE TEMP TABLE sample ("column;name" text);
            INSERT INTO sample /* block ; comment */ VALUES ('first;second'), (E'can\'t;stop');
            DO $body$
            BEGIN
                PERFORM 'inside;literal';
                /* nested block; /* nested again; */ still inside; */
            END;
            $body$;
            SELECT "column;name" FROM sample;
            """;

        var statements = DatabaseMigrationRunner.SplitPostgreSqlStatements(script);

        Assert.Equal(4, statements.Count);
        Assert.StartsWith("CREATE TEMP TABLE", statements[0]);
        Assert.Contains("E'can\\'t;stop'", statements[1]);
        Assert.StartsWith("DO $body$", statements[2]);
        Assert.Contains("END;", statements[2]);
        Assert.StartsWith("SELECT \"column;name\"", statements[3]);
    }

    [Fact]
    public void Splitter_rejects_an_unterminated_quoted_body()
    {
        Assert.Throws<InvalidOperationException>(
            () => DatabaseMigrationRunner.SplitPostgreSqlStatements("DO $body$ BEGIN PERFORM 1;"));
    }
}
