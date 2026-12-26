# =============================================================================
# postgres_sql — the SQL text a Postgres scan sends.
# =============================================================================
#
# The texts, built from the binding's params, the server's answers about the
# relation and the snapshot, and nothing else:
#
#   probe of a table   SELECT * FROM "<schema>"."<table>"
#   probe of a query   the query text as written
#   COPY of a table    COPY (SELECT "<c1>", "<c2>" FROM "<schema>"."<table>"
#                          [LIMIT <n>]) TO STDOUT (FORMAT binary)
#   COPY of a query    COPY (<query without one final ;>\n) TO STDOUT
#                          (FORMAT binary)
#   pages of a table   SELECT relkind, relpages FROM pg_catalog.pg_class
#                          WHERE oid = E'"<schema>"."<table>"'::pg_catalog.regclass
#   COPY of a ctid     the table's COPY with ` WHERE ctid < '(<b>,0)'`,
#   split                  ` WHERE ctid >= '(<a>,0)' AND ctid < '(<b>,0)'` or
#                          ` WHERE ctid >= '(<a>,0)'` after the table's name
#   bounds of a        SELECT MIN("<c>"), MAX("<c>") FROM (<query>\n) AS p
#   partition column
#   COPY of a          COPY (SELECT * FROM (<query>\n) AS p WHERE <range>)
#   partition range        TO STDOUT (FORMAT binary), <range> being
#                          `"<c>" < <cut> OR "<c>" IS NULL`,
#                          `"<c>" >= <cut> AND "<c>" < <cut>` or `"<c>" >= <cut>`
#   the snapshot       SELECT pg_export_snapshot(), and
#                          SET TRANSACTION SNAPSHOT '<id>'
#
# Inside a partition's text `<query>` is the query without one final `;`, as
# in its COPY. The relation's name in the pages statement is an escape-string
# literal (`E'...'`), every backslash and single quote in it doubled, so it
# reads the same whatever `standard_conforming_strings` says. A snapshot id is
# written only when it is the server's form (hex digits and `-`).
#
# An identifier is double-quoted with each `"` doubled, so its case is kept as
# written and no name can end the quotes early. The query is the database's own
# SQL: it is never parsed, and the only change made to it is that one final `;`
# (and any spaces or control characters after it) is left out of the COPY,
# where Postgres refuses it inside the parentheses (42601). It is followed by a
# newline so a trailing `--` comment cannot swallow the closing parenthesis.
# =============================================================================

from db_source_postgres.postgres_split import pg_partition_cut


comptime PG_BEGIN_READ_ONLY = "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY"
"""The statement that opens the one transaction a scan reads inside."""

comptime PG_COMMIT = "COMMIT"
"""The statement that ends it."""

comptime PG_EXPORT_SNAPSHOT = "SELECT pg_export_snapshot()"
"""The statement the coordinating transaction exports its snapshot with."""

comptime _PG_TAIL = ") TO STDOUT (FORMAT binary)"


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
    return sql + String(_PG_TAIL)


def pg_copy_query_sql(query: String) -> String:
    """The binary COPY of the result of `query`, as written but for one final
    `;` and the spaces and control characters after it, which a statement may
    end with and a COPY's parentheses may not hold."""
    return (
        String("COPY (")
        + _without_final_semicolon(query)
        + String("\n")
        + String(_PG_TAIL)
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


def _escape_literal(text: String) -> String:
    """`text` inside an escape-string literal: `E'...'` with each backslash
    and each single quote doubled."""
    var out = List[UInt8]()
    out.append(UInt8(ord("E")))
    out.append(UInt8(ord("'")))
    var b = text.as_bytes()
    for i in range(len(b)):
        out.append(b[i])
        if b[i] == UInt8(ord("'")) or b[i] == UInt8(ord("\\")):
            out.append(b[i])
    out.append(UInt8(ord("'")))
    return String(unsafe_from_utf8=Span(out))


def pg_table_pages_sql(schema: String, table: String) -> String:
    """The statement that reads the kind and the page count of
    `schema`.`table` from `pg_class`: one row, `relkind` and `relpages`."""
    return (
        String("SELECT relkind, relpages FROM pg_catalog.pg_class WHERE oid = ")
        + _escape_literal(_qualified(schema, table))
        + String("::pg_catalog.regclass")
    )


def _ctid(page: Int) -> String:
    return String("'(") + String(page) + String(",0)'")


def pg_copy_table_split_sql(
    schema: String,
    table: String,
    columns: List[String],
    first_page: Int,
    end_page: Int,
) -> String:
    """The binary COPY of `columns` of `schema`.`table` on the pages from
    `first_page` up to, not including, `end_page`. A `first_page` of 0 has no
    lower bound and an `end_page` below 0 no upper bound; with neither, it is
    the table's COPY."""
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
    if first_page > 0:
        sql += String(" WHERE ctid >= ") + _ctid(first_page)
        if end_page >= 0:
            sql += String(" AND ctid < ") + _ctid(end_page)
    elif end_page >= 0:
        sql += String(" WHERE ctid < ") + _ctid(end_page)
    return sql + String(_PG_TAIL)


def pg_partition_bounds_sql(query: String, column: String) -> String:
    """The statement that reads the MIN and MAX of `column` in `query`'s
    result. A probe describes it, so a query that cannot be read as a
    subquery is refused before the frame is built."""
    var c = pg_quote_identifier(column)
    return (
        String("SELECT MIN(")
        + c
        + String("), MAX(")
        + c
        + String(") FROM (")
        + _without_final_semicolon(query)
        + String("\n) AS p")
    )


def pg_copy_partition_sql(
    query: String, column: String, lo: Int64, hi: Int64, count: Int, i: Int
) -> String:
    """The binary COPY of range `i` of `count` of `query` on `column`, cut
    between `lo` and `hi` (postgres_split.mojo). One range is the query's
    COPY."""
    if count == 1:
        return pg_copy_query_sql(query)
    var c = pg_quote_identifier(column)
    var cond: String
    if i == 0:
        cond = (
            c
            + String(" < ")
            + String(pg_partition_cut(lo, hi, count, 1))
            + String(" OR ")
            + c
            + String(" IS NULL")
        )
    else:
        cond = c + String(" >= ") + String(pg_partition_cut(lo, hi, count, i))
        if i < count - 1:
            cond += (
                String(" AND ")
                + c
                + String(" < ")
                + String(pg_partition_cut(lo, hi, count, i + 1))
            )
    return (
        String("COPY (SELECT * FROM (")
        + _without_final_semicolon(query)
        + String("\n) AS p WHERE ")
        + cond
        + String(_PG_TAIL)
    )


def pg_is_snapshot_id(id: String) -> Bool:
    """Whether `id` has the form `pg_export_snapshot()` answers: one to 64
    hex digits and `-`, nothing else."""
    var b = id.as_bytes()
    if len(b) == 0 or len(b) > 64:
        return False
    for i in range(len(b)):
        var c = b[i]
        var hex = (
            (c >= UInt8(ord("0")) and c <= UInt8(ord("9")))
            or (c >= UInt8(ord("A")) and c <= UInt8(ord("F")))
            or (c >= UInt8(ord("a")) and c <= UInt8(ord("f")))
        )
        if not hex and c != UInt8(ord("-")):
            return False
    return True


def pg_set_snapshot_sql(id: String) -> String:
    """The statement a split's transaction imports the snapshot `id` with;
    `id` is one `pg_is_snapshot_id` accepts."""
    return String("SET TRANSACTION SNAPSHOT '") + id + String("'")
