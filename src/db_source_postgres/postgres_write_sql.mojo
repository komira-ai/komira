# =============================================================================
# postgres_write_sql — the SQL text a Postgres table write sends.
# =============================================================================
#
# The texts, built from the target's names, the frame's columns and nothing
# else (the identifiers are quoted as postgres_sql.mojo quotes them):
#
#   CREATE        CREATE TABLE "<schema>"."<table>" ("<c1>" <type>, ...)
#   DROP          DROP TABLE IF EXISTS "<schema>"."<table>"
#   DELETE        DELETE FROM "<schema>"."<table>"
#   catalog       SELECT a.attname::text, a.atttypid::text,
#                     (a.attnotnull AND NOT a.atthasdef)::text
#                     FROM pg_catalog.pg_attribute a
#                     WHERE a.attrelid = to_regclass(E'"<schema>"."<table>"')
#                     AND a.attnum > 0 AND NOT a.attisdropped
#                     ORDER BY a.attnum
#                 one row per live column: its name, its type OID and whether
#                 it is NOT NULL with no default; no row when there is no
#                 such table
#   COPY          COPY "<schema>"."<table>" ("<c1>", ...)
#                     FROM STDIN (FORMAT binary)
#
# With an empty schema the table's name is `"<table>"` alone, which the
# server resolves along its search path. The relation's name in the catalog
# statement is an escape-string literal (`E'...'`), every backslash and
# single quote in it doubled.
# =============================================================================

from db_source_postgres.postgres_sql import _escape_literal, pg_quote_identifier
from db_source_postgres.postgres_write_types import PgWriteColumn


def pg_write_table_name(schema: String, table: String) -> String:
    """The table's name as SQL: `"<schema>"."<table>"`, or `"<table>"` when
    `schema` is empty."""
    if schema.byte_length() == 0:
        return pg_quote_identifier(table)
    return pg_quote_identifier(schema) + String(".") + pg_quote_identifier(table)


def pg_create_table_sql(
    schema: String, table: String, columns: List[PgWriteColumn]
) -> String:
    """The CREATE TABLE of `columns`, each with the type its plan declares."""
    var sql = String("CREATE TABLE ") + pg_write_table_name(schema, table) + String(" (")
    for c in range(len(columns)):
        if c > 0:
            sql += String(", ")
        sql += pg_quote_identifier(columns[c].name) + String(" ") + columns[c].declared
    return sql + String(")")


def pg_drop_table_sql(schema: String, table: String) -> String:
    """The statement that drops the table if it exists."""
    return String("DROP TABLE IF EXISTS ") + pg_write_table_name(schema, table)


def pg_delete_rows_sql(schema: String, table: String) -> String:
    """The statement that deletes every row of the table."""
    return String("DELETE FROM ") + pg_write_table_name(schema, table)


def pg_table_columns_sql(schema: String, table: String) -> String:
    """The statement that reads the live columns of the table in order: name,
    type OID and whether it must be given (NOT NULL with no default), all as
    text. No row means there is no such table."""
    return (
        String("SELECT a.attname::text, a.atttypid::text, ")
        + String("(a.attnotnull AND NOT a.atthasdef)::text ")
        + String("FROM pg_catalog.pg_attribute a WHERE a.attrelid = to_regclass(")
        + _escape_literal(pg_write_table_name(schema, table))
        + String(") AND a.attnum > 0 AND NOT a.attisdropped ORDER BY a.attnum")
    )


def pg_copy_in_sql(
    schema: String, table: String, names: List[String]
) -> String:
    """The binary COPY into the table's columns `names`, in that order."""
    var list = String("")
    for i in range(len(names)):
        if i > 0:
            list += String(", ")
        list += pg_quote_identifier(names[i])
    return (
        String("COPY ")
        + pg_write_table_name(schema, table)
        + String(" (")
        + list
        + String(") FROM STDIN (FORMAT binary)")
    )
