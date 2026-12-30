# =============================================================================
# sql_run/sql_run.mojo -- SQL text bound here, its plan run in this process
# =============================================================================
#
# Test-only. `SqlEngine` holds what the SQL side of a session holds (a table
# catalog, `sql.sql_catalog.SqlCatalog`, and the Parquet footers its binder
# reads, `parquet_footers.ParquetFooters`) beside an engine context
# (`sdk_exec.engine_context.EngineContext`) that runs the bound plans. The
# context holds no table: the catalog is the engine's caller's, as it is the
# SQL shell's, and a plan's scans carry their own sources.
#
# `run_sql` takes one statement through these steps, each refusal naming the
# step that refused with the step's own message unchanged:
#
#   parse    tokenize and parse (`sql.sql_parse_text.parse_sql_text`); the
#            line and column where the text stopped parsing are left on
#            `SqlEngine.parse_position`, beside the refusal
#   bind     bind against the catalog and footers (`sql.sql_binder`); a
#            `COPY ... TO`'s destination and compression, and a partitioned
#            COPY's target directory, are checked here (`engine_write`,
#            `engine_write_partitioned`), so a refused COPY touches no file;
#            `CREATE TABLE AS` is refused (`STATEMENT_NOT_A_QUERY`)
#   optimize, lower, execute
#            the plan run by `sdk_exec.engine_plan.run_plan_with`
#   execute  a COPY's answer written as a local Parquet, CSV or
#            newline-delimited JSON file in the statement's CSV options, or
#            with PARTITION_BY as a Hive-partitioned directory of such files,
#            answering one row, the BIGINT column `Count`
#
# Each statement starts with an empty footer reader, so the binder reads each
# file as it is then; the plan door reads the files' footers again for
# lowering. Each call counts one statement on `statements_parsed` as it starts
# to parse and clears `parse_position`. The parse and bind steps record the
# phase timers `PH_PARSE` and `PH_BIND` (`phase_timers`); the plan door records
# the rest.
#
# A form takes a `RunControl`: the plan's run polls its cancel token and counts
# its segments into its progress; parse, bind and a COPY's write do not poll it.
# A form takes the `ScanFsOpener` a scan of a remote store reads through;
# without one it is `LocalOnlyScanFs`. Nothing raises: a refusal is a value.

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from csv.csv_write_dialect import CsvWriteDialect
from fs.scan_fs import ScanFsOpener
from iceberg_catalog import IcebergCatalog
from iceberg_scan.table_ref import iceberg_scan_binding, resolve_iceberg_table
from parquet_footers.parquet_footers import ParquetFooters
from phase_timers.phase_timers import PH_BIND, PH_PARSE, pt_now, pt_record
from pipeline_exec.source_parquet import LocalOnlyScanFs
from plan_ir.logical_plan import LogicalPlan
from scan_source.source_variant import SourceVariant
from sdk_exec.engine_context import EngineContext
from sdk_exec.engine_options import EngineOptions
from sdk_exec.engine_plan import (
    OPTIMIZE_UNRESOLVED_SCALAR as _OPTIMIZE_UNRESOLVED_SCALAR,
    STEP_BIND as _STEP_BIND,
    STEP_EXECUTE as _STEP_EXECUTE,
    STEP_LOWER as _STEP_LOWER,
    STEP_OPTIMIZE as _STEP_OPTIMIZE,
    SqlOutcome as _SqlOutcome,
    SqlRefusal as _SqlRefusal,
    run_plan_with,
)
from sdk_exec.engine_write import check_copy_target, count_result, write_copy_result
from sdk_exec.engine_write_partitioned import (
    check_partitioned_target,
    write_partitioned_result,
)
from sdk_exec.run_control import RunControl
from sql.sql_ast import STMT_COPY, STMT_QUERY
from sql.sql_binder import bind_statement
from sql.sql_catalog import SqlCatalog
from sql.sql_frontend import (
    STATEMENT_NOT_A_QUERY as _SQL_STATEMENT_NOT_A_QUERY,
)
from sql.sql_parse_text import parse_sql_text
from sql.sql_position import SqlPosition
from sql_parquet_catalog.catalog_tables import register_parquet_table

comptime STEP_PARSE = "parse"
comptime STEP_BIND = _STEP_BIND
comptime STEP_OPTIMIZE = _STEP_OPTIMIZE
comptime STEP_LOWER = _STEP_LOWER
comptime STEP_EXECUTE = _STEP_EXECUTE
comptime OPTIMIZE_UNRESOLVED_SCALAR = _OPTIMIZE_UNRESOLVED_SCALAR
"""Refusal (step `optimize`): `sdk_exec.engine_plan`'s."""
comptime SqlOutcome = _SqlOutcome
"""`sdk_exec.engine_plan.SqlOutcome`: the batches, or the step that refused
and why."""
comptime SqlRefusal = _SqlRefusal
"""`sdk_exec.engine_plan.SqlRefusal`."""
comptime STATEMENT_NOT_A_QUERY = _SQL_STATEMENT_NOT_A_QUERY
"""Refusal (step `bind`): CREATE TABLE AS, which writes into a catalog table,
and no catalog is bound to write into. `sql.sql_frontend`'s name."""


struct SqlEngine(Movable):
    """The catalog and footers SQL text binds against, and the engine context
    its plans run on."""

    var catalog: SqlCatalog
    """The tables a statement names. `register_parquet` and
    `register_iceberg_table` add one; any other source is added through
    `SqlCatalog`'s own calls."""
    var footers: ParquetFooters
    """The footer reader the binder reads, replaced as each statement starts."""
    var engine: EngineContext
    """The context the plans run on. It holds no table."""
    var statements_parsed: Int
    """How many statements `run_sql` has started to parse here, whether they
    then ran or were refused; 0 for a new one."""
    var parse_position: Optional[SqlPosition]
    """Where the text of the last `run_sql` call stopped parsing (line and
    column, from 1): set when that call was refused at step `parse`, `None`
    when it parsed and for a new engine. The refusal itself
    (`SqlRefusal`) is `sdk_exec.engine_plan`'s and carries no position."""

    def __init__(out self, options: EngineOptions = EngineOptions()) raises:
        """An empty catalog over a context started with `options`.

        Raises:
            The context's error when it does not start
            (`ENGINE_OPTIONS_INVALID` for an option it refuses).
        """
        self.engine = EngineContext(options)
        self.catalog = SqlCatalog()
        self.footers = ParquetFooters()
        self.statements_parsed = 0
        self.parse_position = None


def register_parquet(mut sql: SqlEngine, name: String, path: String) raises:
    """Register Parquet files `path` as table `name`, with the schema their own
    footers give (`sql_parquet_catalog.register_parquet_table`): a file, a glob or
    a directory, whose Hive `key=value` directories become columns. Nothing is
    registered when a footer does not read.

    Raises:
        Error naming `path` when it is not readable flat Parquet, when no file
        matches or when the files' schemas differ.
    """
    register_parquet_table(sql.catalog, name, path, sql.footers)


def register_iceberg_table[
    C: IcebergCatalog
](
    mut sql: SqlEngine,
    name: String,
    mut catalog: C,
    namespace: String,
    table: String,
    allow_moved_paths: Bool = False,
) raises:
    """Register the Iceberg table `namespace.table` of `catalog` as `name`:
    the scan `iceberg_scan('<metadata path>')` builds, pinned to the snapshot
    current now. With `allow_moved_paths` a stored file URI that starts with
    the table's recorded location is read from the table's root instead.

    The call is synchronous: it builds the `BlockingRuntime` of the call, whose
    reactor the catalog's requests run on.

    Raises:
        Error from the catalog when it does not know the table;
        `NestedRuntimeError` when the calling thread drives a runtime (the
        runtime of the call cannot start there), before the catalog is asked;
        `ICEBERG_PATH_UNSUPPORTED` when the metadata location is not local; an
        `iceberg_scan` error naming what in the metadata cannot be read.
        Nothing is registered then.
    """
    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var resolved = catalog.load_table[BlockingRuntime[NoopSink]](
        reactor, namespace, table
    )
    var pinned = resolve_iceberg_table(
        resolved.metadata_location, allow_moved_paths, None
    )
    sql.catalog.add_source(
        name, SourceVariant.from_binding(iceberg_scan_binding(pinned))
    )


def run_sql(mut sql: SqlEngine, text: String) -> SqlOutcome:
    """Run the statement `text` (a query, or a `COPY ... TO` a local file),
    reading the local file system only."""
    return run_sql_with(sql, text, LocalOnlyScanFs(), RunControl())


def run_sql(mut sql: SqlEngine, text: String, control: RunControl) -> SqlOutcome:
    """`run_sql` under `control`: a cancel on it stops the plan's run at its
    next check, refused at step `execute`, and the run counts its segments into
    the control's progress."""
    return run_sql_with(sql, text, LocalOnlyScanFs(), control)


def run_sql_with[
    R: ScanFsOpener
](mut sql: SqlEngine, text: String, var opener: R) -> SqlOutcome:
    """`run_sql`, a Parquet scan of a remote store reading through the file
    system `opener` opens on its bucket."""
    return run_sql_with(sql, text, opener^, RunControl())


def run_sql_with[
    R: ScanFsOpener
](
    mut sql: SqlEngine, text: String, var opener: R, control: RunControl
) -> SqlOutcome:
    """`run_sql_with` under `control` (see `run_sql`)."""
    sql.footers = ParquetFooters()
    sql.statements_parsed += 1
    sql.parse_position = None
    var step = String(STEP_PARSE)
    var stopped_at = SqlPosition(0, 0)
    var plan: LogicalPlan
    var copy = False
    var dest = String("")
    var fmt = UInt8(0)
    var codec = UInt8(0)
    var partition_by = List[String]()
    var dialect = CsvWriteDialect()
    try:
        var t_parse = pt_now()
        var stmt = parse_sql_text(text, stopped_at)
        pt_record[PH_PARSE](t_parse)
        step = String(STEP_BIND)
        var t_bind = pt_now()
        var bound = bind_statement(stmt, sql.catalog, sql.footers)
        pt_record[PH_BIND](t_bind)
        if bound.kind == STMT_COPY:
            check_copy_target(bound.dest_path, bound.fmt, bound.codec)
            if len(bound.partition_by) > 0:
                check_partitioned_target(bound.dest_path, bound.partition_by)
        elif bound.kind != STMT_QUERY:
            raise Error(
                String(STATEMENT_NOT_A_QUERY)
                + ": CREATE TABLE AS writes into a catalog table, and no"
                " catalog is bound; write COPY (<query>) TO '<file>.parquet'"
                " to write a file"
            )
        copy = bound.kind == STMT_COPY
        dest = bound.dest_path
        fmt = bound.fmt
        codec = bound.codec
        partition_by = bound.partition_by.copy()
        dialect = bound.csv.copy()
        plan = bound.take_plan()
    except e:
        if step == STEP_PARSE:
            sql.parse_position = Optional(stopped_at.copy())
        return SqlOutcome(step^, String(e))
    var ran = run_plan_with(sql.engine, plan^, opener^, control)
    if not copy or ran.refusal:
        return ran^
    try:
        var rows: Int
        if len(partition_by) > 0:
            rows = write_partitioned_result(
                ran.batches.pop(), dest, fmt, codec, partition_by, dialect
            )
        else:
            rows = write_copy_result(ran.batches.pop(), dest, fmt, codec, dialect)
        var outcome = SqlOutcome()
        outcome.batches.append(count_result(rows))
        return outcome^
    except e:
        return SqlOutcome(String(STEP_EXECUTE), String(e))
