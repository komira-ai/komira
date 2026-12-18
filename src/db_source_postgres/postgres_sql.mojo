# =============================================================================
# postgres_sql — the SQL text a Postgres scan sends.
# =============================================================================
#
# Four texts, built from the binding's params and nothing else:
#
#   probe of a table   SELECT * FROM "<schema>"."<table>"
#   probe of a query   the query text as written
#   COPY of a table    COPY (SELECT "<c1>", "<c2>" FROM "<schema>"."<table>"
#                          [LIMIT <n>]) TO STDOUT (FORMAT binary)
#   COPY of a query    COPY (<query without one final ;>\n) TO STDOUT
#                          (FORMAT binary)
#
# An identifier is double-quoted with each `"` doubled, so its case is kept as
# written and no name can end the quotes early. The query is the database's own
# SQL: it is never parsed, and the only change made to it is that one final `;`
# (and any spaces or control characters after it) is left out of the COPY,
# where Postgres refuses it inside the parentheses (42601). It is followed by a
# newline so a trailing `--` comment cannot swallow the closing parenthesis.
# =============================================================================


comptime PG_BEGIN_READ_ONLY = "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY"
"""The statement that opens the one transaction a scan reads inside."""

comptime PG_COMMIT = "COMMIT"
"""The statement that ends it."""


def pg_quote_identifier(name: String) -> String:
    """`name` as a SQL identifier: in double quotes, each double quote
    doubled."""
    var out = List[UInt8]()
    out.append(UInt8(ord('"')))
    var b = name.as_bytes()
    for i in range(len(b)):
        out.append(b[i])
        if b[i] == UInt8(ord('"')):
            out.append(b[i])
    out.append(UInt8(ord('"')))
    return String(unsafe_from_utf8=Span(out))


def _qualified(schema: String, table: String) -> String:
    return pg_quote_identifier(schema) + String(".") + pg_quote_identifier(table)


def pg_probe_table_sql(schema: String, table: String) -> String:
    """The statement a probe describes to learn a table's columns."""
    return String("SELECT * FROM ") + _qualified(schema, table)


def pg_copy_table_sql(
    schema: String, table: String, columns: List[String], limit: Int
) -> String:
    """The binary COPY of `columns` of `schema`.`table`, in that order, with
    `LIMIT limit` when `limit` is not negative."""
    var names = String("")
    for i in range(len(columns)):
        if i > 0:
            names += String(", ")
        names += pg_quote_identifier(columns[i])
    var sql = (
        String("COPY (SELECT ")
        + names
        + String(" FROM ")
        + _qualified(schema, table)
    )
    if limit >= 0:
        sql += String(" LIMIT ") + String(limit)
    return sql + String(") TO STDOUT (FORMAT binary)")


def pg_copy_query_sql(query: String) -> String:
    """The binary COPY of the result of `query`, as written but for one final
    `;` and the spaces and control characters after it, which a statement may
    end with and a COPY's parentheses may not hold."""
    return (
        String("COPY (")
        + _without_final_semicolon(query)
        + String("\n) TO STDOUT (FORMAT binary)")
    )


def _without_final_semicolon(query: String) -> String:
    var b = query.as_bytes()
    var end = len(b)
    while end > 0 and b[end - 1] <= UInt8(32):
        end -= 1
    if end == 0 or b[end - 1] != UInt8(ord(";")):
        return query.copy()
    var out = List[UInt8]()
    for i in range(end - 1):
        out.append(b[i])
    return String(unsafe_from_utf8=Span(out))
