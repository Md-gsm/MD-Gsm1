namespace MDGsm.Infrastructure.Persistence;

internal static class PostgreSqlStatementSplitter
{
    internal static IReadOnlyList<string> Split(string script)
    {
        ArgumentNullException.ThrowIfNull(script);
        var statements = new List<string>();
        var start = 0;
        var index = 0;
        var state = State.Normal;
        var dollarTag = string.Empty;
        var blockDepth = 0;
        var escapeString = false;

        while (index < script.Length)
        {
            var current = script[index];
            var next = index + 1 < script.Length ? script[index + 1] : '\0';

            if (state == State.LineComment)
            {
                if (current == '\n') state = State.Normal;
                index++;
                continue;
            }

            if (state == State.BlockComment)
            {
                if (current == '/' && next == '*') { blockDepth++; index += 2; }
                else if (current == '*' && next == '/') { blockDepth--; index += 2; if (blockDepth == 0) state = State.Normal; }
                else index++;
                continue;
            }

            if (state == State.SingleQuoted)
            {
                if (escapeString && current == '\\' && index + 1 < script.Length) index += 2;
                else if (current == '\'' && next == '\'') index += 2;
                else if (current == '\'') { state = State.Normal; escapeString = false; index++; }
                else index++;
                continue;
            }

            if (state == State.DoubleQuoted)
            {
                if (current == '"' && next == '"') index += 2;
                else if (current == '"') { state = State.Normal; index++; }
                else index++;
                continue;
            }

            if (state == State.DollarQuoted)
            {
                if (script.AsSpan(index).StartsWith(dollarTag.AsSpan(), StringComparison.Ordinal))
                {
                    index += dollarTag.Length;
                    dollarTag = string.Empty;
                    state = State.Normal;
                }
                else index++;
                continue;
            }

            if (current == '-' && next == '-') { state = State.LineComment; index += 2; continue; }
            if (current == '/' && next == '*') { state = State.BlockComment; blockDepth = 1; index += 2; continue; }
            if (current == '\'')
            {
                state = State.SingleQuoted;
                escapeString = IsEscapeString(script, index);
                index++;
                continue;
            }
            if (current == '"') { state = State.DoubleQuoted; index++; continue; }
            if (current == '$' && TryReadDollarTag(script, index, out var tag))
            {
                state = State.DollarQuoted;
                dollarTag = tag;
                index += tag.Length;
                continue;
            }
            if (current == ';')
            {
                var statement = script[start..(index + 1)].Trim();
                if (statement.Length > 0) statements.Add(statement);
                start = index + 1;
            }
            index++;
        }

        if (state is State.SingleQuoted or State.DoubleQuoted or State.DollarQuoted or State.BlockComment)
            throw new InvalidOperationException("SQL migration contains an unterminated quoted value or block comment.");

        var trailing = script[start..].Trim();
        if (trailing.Length > 0) statements.Add(trailing);
        return statements;
    }

    private static bool IsEscapeString(string script, int quoteIndex)
    {
        if (quoteIndex == 0 || script[quoteIndex - 1] is not ('E' or 'e')) return false;
        return quoteIndex < 2 || !(char.IsLetterOrDigit(script[quoteIndex - 2]) || script[quoteIndex - 2] == '_');
    }

    private static bool TryReadDollarTag(string script, int start, out string tag)
    {
        tag = string.Empty;
        var cursor = start + 1;
        if (cursor >= script.Length) return false;
        if (script[cursor] == '$') { tag = "$$"; return true; }
        if (!(script[cursor] == '_' || char.IsAsciiLetter(script[cursor]))) return false;
        cursor++;
        while (cursor < script.Length && (script[cursor] == '_' || char.IsAsciiLetterOrDigit(script[cursor]))) cursor++;
        if (cursor >= script.Length || script[cursor] != '$') return false;
        tag = script[start..(cursor + 1)];
        return true;
    }

    private enum State { Normal, LineComment, BlockComment, SingleQuoted, DoubleQuoted, DollarQuoted }
}
