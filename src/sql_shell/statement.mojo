# =============================================================================
# sql_shell/statement.mojo -- SQL text to the plan bytes the plan door runs
# =============================================================================
#
# `plan_statement` takes one SQL statement through the steps `run_sql` takes
# in libkomira today, up to the plan: tokenize and parse
# (`sql.sql_parse_text.parse_sql_text`, which also finds where a text stopped
# parsing), bind against a catalog and a footer reader
# (`sql.sql_binder.bind_statement`), then encode the bound plan as a
# `komira.plan.v1` envelope (`plan_wire`): a query as a plan, a `COPY ... TO`
# a local file as a plan and its write target. Nothing runs and libkomira is
# not called.
#
# Refusals keep today's steps and text (`refusal.ShellRefusal`): a parse or
# tokenize error is step `parse`, with the place the text stopped; a bind
# error is step `bind`, with the binder's message unchanged. Three refusals
# are this module's own, all at step `bind`, because the plan door cannot run
# what they name:
#
# - `CREATE TABLE AS` with no table file given: `STATEMENT_NOT_A_QUERY`,
#   word for word the text `run_sql` refuses it with (no catalog in the engine
#   to write into). Given the path of a table file (`table_file`), a
#   `CREATE TABLE <t> AS <query>` is its query's plan with a write target, a
#   Parquet file (Snappy) at that path, and the plan names `t` as the table
#   it creates; a `t` the catalog already holds is refused,
#   `TABLE_ALREADY_EXISTS`, unless the statement is `CREATE OR REPLACE`.
# - `COPY ... TO ... (PARTITION_BY ...)`: `COPY_PARTITION_BY_UNSERVED`; the
#   envelope's write target holds a path, a format and a codec, no partition
#   columns.
# - `COPY ... TO` a CSV file with options other than DuckDB's defaults
#   (delimiter, quote, escape, NULL text, header, date and timestamp formats):
#   `COPY_CSV_OPTIONS_UNSERVED`, for the same reason.
#
# These two COPY refusals are made before the destination is looked at, so a
# COPY with PARTITION_BY or CSV options to a URL is refused by them, not by
# the engine's refusal of the URL.
#
# A plan the codec cannot carry is refused at step `bind` with the codec's own
# `PLAN_WIRE_UNSUPPORTED_*` message: a scan of a table registered from memory,
# whose rows are live data, is one.

from arrow.write_target import WCOMP_SNAPPY, WFMT_CSV, WFMT_PARQUET, WriteTarget
from csv.csv_write_dialect import CsvWriteDialect
from file_binding.parquet_footer_reader import ParquetFooterReader
from plan_wire import plan_to_bytes, plan_to_bytes_with_write_target
from sql.sql_ast import STMT_COPY, STMT_QUERY
from sql.sql_binder import bind_statement
from sql.sql_catalog import SqlCatalog
from sql.sql_frontend import STATEMENT_NOT_A_QUERY
from sql.sql_parse_text import parse_sql_text
from sql.sql_position import SqlPosition

from .refusal import STEP_BIND, STEP_PARSE, ShellRefusal

comptime COPY_PARTITION_BY_UNSERVED = "COPY_PARTITION_BY_UNSERVED"
"""Refusal (step `bind`): a `COPY ... TO` with `PARTITION_BY`, which the plan
door's write target cannot carry."""
comptime TABLE_ALREADY_EXISTS = "TABLE_ALREADY_EXISTS"
"""Refusal (step `bind`): `CREATE TABLE <t> AS` names a table the catalog
already holds (write `CREATE OR REPLACE TABLE` to replace it)."""
comptime COPY_CSV_OPTIONS_UNSERVED = "COPY_CSV_OPTIONS_UNSERVED"
"""Refusal (step `bind`): a `COPY ... TO` a CSV file with options other than
DuckDB's defaults, which the plan door's write target cannot carry."""


struct ShellPlan(Copyable, Movable):
    """One statement as the plan door takes it: the `WirePlanEnvelope` bytes,
    and whether they carry a write target (a `COPY ... TO`, or a `CREATE
    TABLE AS` given a table file), whose answer is one row, the BIGINT column
    `Count`. For a `CREATE TABLE AS`, `creates` names the table and `file` the
    Parquet file the plan writes; both are empty for every other statement."""

    var bytes: List[UInt8]
    var writes: Bool
    var creates: String
    """The table a `CREATE TABLE AS` creates; empty for any other statement."""
    var file: String
    """The Parquet file a `CREATE TABLE AS` writes; empty for any other
    statement."""

    def __init__(
        out self,
        var bytes: List[UInt8],
        writes: Bool,
        var creates: String = String(""),
        var file: String = String(""),
    ):
        self.bytes = bytes^
        self.writes = writes
        self.creates = creates^
        self.file = file^


def _same(a: Optional[UInt8], b: Optional[UInt8]) -> Bool:
    if a and b:
        return a.value() == b.value()
    return not a and not b


def _default_csv_dialect(d: CsvWriteDialect) -> Bool:
    """True when `d` is DuckDB's default CSV dialect (`CsvWriteDialect()`):
    the only one a write target writes."""
    var want = CsvWriteDialect()
    return (
        d.delimiter == want.delimiter
        and _same(d.quote, want.quote)
        and _same(d.escape, want.escape)
        and d.null_text == want.null_text
        and d.header == want.header
        and not d.date_format
        and not d.timestamp_format
    )


def plan_statement[
    P: ParquetFooterReader
](
    sql: String, catalog: SqlCatalog, footers: P, table_file: String = String("")
) raises ShellRefusal -> ShellPlan:
    """The plan bytes of the one statement `sql`, bound against `catalog`
    with Parquet footers read through `footers`. A `CREATE TABLE AS` is
    planned only when `table_file`, the Parquet file it is to write, is given.

    Raises:
        ShellRefusal at step `parse` (with the place the text stopped) or
        `bind`, each with the step's own message; at `bind` also
        `STATEMENT_NOT_A_QUERY`, `TABLE_ALREADY_EXISTS`,
        `COPY_PARTITION_BY_UNSERVED`, `COPY_CSV_OPTIONS_UNSERVED` and the codec's `PLAN_WIRE_UNSUPPORTED_*`
        refusals.
    """
    var step = String(STEP_PARSE)
    var stopped_at = SqlPosition(0, 0)
    try:
        var stmt = parse_sql_text(sql, stopped_at)
        step = String(STEP_BIND)
        var bound = bind_statement(stmt, catalog, footers)
        if bound.kind == STMT_COPY:
            if len(bound.partition_by) > 0:
                raise Error(
                    String(COPY_PARTITION_BY_UNSERVED)
                    + ": COPY ... TO '" + bound.dest_path
                    + "' (PARTITION_BY ...): the plan's write target holds a"
                    " path, a format and a codec, and no partition columns"
                )
            if bound.fmt == WFMT_CSV and not _default_csv_dialect(bound.csv):
                raise Error(
                    String(COPY_CSV_OPTIONS_UNSERVED)
                    + ": COPY ... TO '" + bound.dest_path
                    + "' (FORMAT csv, ...): the plan's write target writes"
                    " CSV with DuckDB's default delimiter, quote, escape, NULL"
                    " text, header and formats only"
                )
        elif bound.kind != STMT_QUERY and table_file.byte_length() > 0:
            if catalog.has(bound.register_as) and not stmt.replace:
                raise Error(
                    String(TABLE_ALREADY_EXISTS) + ": CREATE TABLE "
                    + bound.register_as + " AS names a table this session"
                    " already holds; write CREATE OR REPLACE TABLE to replace it"
                )
            var created = bound.take_plan()
            return ShellPlan(
                plan_to_bytes_with_write_target(
                    created, WriteTarget(table_file, WFMT_PARQUET, WCOMP_SNAPPY)
                ),
                True,
                bound.register_as,
                table_file,
            )
        elif bound.kind != STMT_QUERY:
            raise Error(
                String(STATEMENT_NOT_A_QUERY)
                + ": CREATE TABLE AS writes into a catalog table, and no"
                " catalog is bound; write COPY (<query>) TO '<file>.parquet'"
                " to write a file"
            )
        var writes = bound.kind == STMT_COPY
        var target = WriteTarget(bound.dest_path, bound.fmt, bound.codec)
        var plan = bound.take_plan()
        if writes:
            return ShellPlan(plan_to_bytes_with_write_target(plan, target), True)
        return ShellPlan(plan_to_bytes(plan), False)
    except e:
        if step == STEP_PARSE:
            raise ShellRefusal.at_parse(String(e), stopped_at)
        raise ShellRefusal.at_step(step, String(e))
