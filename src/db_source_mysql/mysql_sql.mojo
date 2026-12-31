# =============================================================================
# mysql_sql — the SQL text a MySQL scan sends.
# =============================================================================
#
# Every connection starts with `MY_SET_SESSION`: `NO_BACKSLASH_ESCAPES` is
# added to the session's `sql_mode` (so a string literal is escaped by doubling
# its `'` and nothing else) and the time zone is UTC (so a TIMESTAMP's text is
# UTC). Then, by what the scan does:
#
#   a table's metadata  `my_tables_sql` (the table by name: its type and
#                       engine) and `my_columns_sql` (its columns, in order),
#                       each over
#                       `information_schema` with `TABLE_SCHEMA = DATABASE()`
#   a query's probe     COM_STMT_PREPARE of the query as written (mysql_wire)
#   a read              `MY_ISOLATION`, `MY_SNAPSHOT`, the metadata or the
#                       query as written, the table's SELECT, `MY_COMMIT`
#
# A table's SELECT names the columns it reads, the conditions the pushdown
# offers (mysql_pushdown.mojo) and a LIMIT; every name is in backticks with
# each backtick doubled, every string in single quotes with each `'` doubled.
# A FLOAT column is read as `CAST(<name> AS DOUBLE)`: the text resultset
# writes a FLOAT rounded to 6 significant digits and a DOUBLE whole, and a
# FLOAT widened to DOUBLE keeps its value.
# The query is the database's own SQL: it is never parsed or changed.
# =============================================================================


comptime MY_SET_SESSION = (
    "SET SESSION sql_mode = CONCAT_WS(',', NULLIF(@@SESSION.sql_mode, ''),"
    " 'NO_BACKSLASH_ESCAPES'), time_zone = '+00:00'"
)
"""The statement every connection runs after its login."""

comptime MY_ISOLATION = "SET TRANSACTION ISOLATION LEVEL REPEATABLE READ"
"""The statement that fixes the isolation of the transaction a read opens."""

comptime MY_SNAPSHOT = "START TRANSACTION WITH CONSISTENT SNAPSHOT, READ ONLY"
"""The statement that opens the one transaction a read runs inside."""

comptime MY_COMMIT = "COMMIT"
"""The statement that ends it."""


def my_quote_identifier(name: String) -> String:
    """`name` as a SQL identifier: in backticks, each backtick doubled."""
    return _quoted(name, UInt8(ord("`")))


def my_quote_literal(text: String) -> String:
    """`text` as a string literal under `NO_BACKSLASH_ESCAPES`: in single
    quotes, each single quote doubled."""
    return _quoted(text, UInt8(ord("'")))


def _quoted(text: String, quote: UInt8) -> String:
    var out = List[UInt8]()
    out.append(quote)
    var b = text.as_bytes()
    for i in range(len(b)):
        out.append(b[i])
        if b[i] == quote:
            out.append(b[i])
    out.append(quote)
    return String(unsafe_from_utf8=Span(out))


def my_tables_sql(table: String) -> String:
    """The statement that finds `table` among the current database's tables:
    its name, type and storage engine."""
    return (
        String(
            "SELECT TABLE_NAME, TABLE_TYPE, ENGINE FROM"
            " information_schema.TABLES WHERE TABLE_SCHEMA = DATABASE() AND"
            " TABLE_NAME = "
        )
        + my_quote_literal(table)
    )


def my_columns_sql(table: String) -> String:
    """The statement that lists the columns of the table `table` (a name
    `my_tables_sql` answered), in order."""
    return (
        String(
            "SELECT COLUMN_NAME, DATA_TYPE, COLUMN_TYPE, NUMERIC_PRECISION,"
            " NUMERIC_SCALE, COLLATION_NAME FROM information_schema.COLUMNS"
            " WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = "
        )
        + my_quote_literal(table)
        + String(" ORDER BY ORDINAL_POSITION")
    )


def my_select_sql(
    table: String,
    columns: List[String],
    conditions: List[String],
    limit: Int,
) -> String:
    """`SELECT` of `columns` (in that order) from `table`, with ` WHERE` the
    `conditions` joined by ` AND` when there are any, and ` LIMIT limit` when
    `limit` is not negative."""
    var items = List[String]()
    for i in range(len(columns)):
        items.append(_select_item(columns[i], False))
    return _select_sql(table, items, conditions, limit)


def _select_item(name: String, float32: Bool) -> String:
    """The column `name` in a SELECT list: its quoted name, or for a FLOAT
    column `CAST(<quoted name> AS DOUBLE)`, so its text is not rounded."""
    if float32:
        return String("CAST(") + my_quote_identifier(name) + String(" AS DOUBLE)")
    return my_quote_identifier(name)


def _select_sql(
    table: String,
    items: List[String],
    conditions: List[String],
    limit: Int,
) -> String:
    """`SELECT` of `items`, each written by `_select_item`, from `table`,
    with the conditions and the limit of `my_select_sql`."""
    var names = String("")
    for i in range(len(items)):
        if i > 0:
            names += String(", ")
        names += items[i]
    var sql = (
        String("SELECT ")
        + names
        + String(" FROM ")
        + my_quote_identifier(table)
    )
    for i in range(len(conditions)):
        if i == 0:
            sql += String(" WHERE ")
        else:
            sql += String(" AND ")
        sql += conditions[i]
    if limit >= 0:
        sql += String(" LIMIT ") + String(limit)
    return sql^
