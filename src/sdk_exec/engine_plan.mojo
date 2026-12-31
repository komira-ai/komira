# =============================================================================
# engine_plan -- run_plan: a logical plan to record batches, or a named refusal
# =============================================================================
#
# The route both doors share from the optimizer down. `run_plan` takes a
# logical plan that is already built (decoded from an authored
# `WirePlanEnvelope` by `plan_wire.plan_from_bytes`, or built in Mojo) and, in
# order: optimizes it, then holds each subtree the optimized plan repeats once
# (`optimize_for_run`); lowers it with inputs from the context's footers
# (`lower_for_context`); runs it (`run_lowered_plan_with`). `run_sql` parses
# and binds its text and then runs the same steps (`run_plan_batch`), so a SQL
# query and a plan of the same query take one route to their answer.
#
# Nothing here reads SQL text: this module imports no part of the SQL front
# end (`sql.sql_token`, `sql.sql_parser`, `sql.sql_binder`, `sql.sql_frontend`);
# it imports `sql.sql_position`, which imports nothing, for the place a refusal
# of `run_sql`'s parse step names.
# A plan needs no registered table: a scan leaf carries its own source (its
# paths, schema and orientation), and a Parquet scan of a file no table
# names reads that file's footer for its lowering facts
# (`engine_lower.lowering_inputs`).
#
# A context with scan kinds registered also learns the columns of such a scan
# at step `bind` and reads it through its kind at step `execute`, between the
# optimizer and lowering (`run_plan_batch`).
#
# A step that refuses ends the call, and the outcome says which step
# (`bind`, `optimize`, `lower` or `execute`) and the step's own message unchanged.
# `run_plan`, `run_plan_with` and `run_plan_write` raise nothing; `optimize_for_run` and
# `run_plan_batch` raise, and their callers turn the raise into an outcome.
# `run_plan_with` and `run_plan_write` each have a form that takes a
# `RunControl`, whose cancel stops the run at step `execute` and whose progress
# counts its segments, as `run_sql`'s form does; without one nothing cancels
# the run.
#
# `run_plan_write` is the same route for a plan that has a destination (a
# `WriteTarget`, the envelope's `write_target`): it checks the destination and
# its compression at step `bind`, before the plan runs or any file is touched,
# runs the plan, then writes the answer as a local Parquet, CSV or
# newline-delimited JSON file (`engine_write`, still step `execute`), or, when
# the target carries partition columns, as a Hive-partitioned directory of
# Parquet or CSV files (`engine_write_partitioned`, whose target directory is
# also checked at `bind`), and answers one row, the BIGINT column `Count`,
# exactly as a SQL `COPY ... TO` (with `PARTITION_BY`) does, and with its
# messages word for word.
#
# `SqlOutcome`, `SqlRefusal`, the four step names and `optimize_for_run` are
# defined here and imported by `engine_sql`, so callers of either module find
# them under the names they always had.

from arrow.schema import RecordBatch
from arrow.write_target import WriteTarget
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from fs.scan_fs import ScanFsOpener
from morsel.scan_binding_learn_pass import (
    learn_binding_columns,
    plan_has_served_open_leaf,
)
from morsel.scan_binding_resolve_pass import (
    ResolvedScanSnapshot,
    resolve_plan_binding_leaves,
)
from optimizer.optimizer_config import OptimizerConfig
from optimizer.optimizer_driver import optimize
from optimizer.optimizer_scalar_deps import ScalarDepTable
from optimizer.plan_cse import plan_cse_eliminate
from std.memory import ArcPointer

from phase_timers.phase_timers import PH_LOWER, PH_OPTIMIZE, pt_now, pt_record
from pipeline_exec.source_parquet import LocalOnlyScanFs
from plan_ir.logical_plan import LogicalPlan
from scan_source.scan_registry import ScanRegistry
from sql.sql_position import SqlPosition
from udf_host.runtime import UdfBinding

from .engine_context import EngineContext
from .engine_database import engine_database_reactor
from .engine_execute import run_lowered_plan_with
from .engine_lower import lower_for_context
from .engine_write import check_copy_target, count_result, write_copy_result
from .engine_write_partitioned import (
    check_partitioned_target,
    write_partitioned_result,
)
from .run_control import RunControl

comptime STEP_BIND = "bind"
"""The step at which `run_plan_write` checks the destination; `engine_sql`
binds its statement at the same step."""
comptime STEP_OPTIMIZE = "optimize"
comptime STEP_LOWER = "lower"
comptime STEP_EXECUTE = "execute"

comptime OPTIMIZE_UNRESOLVED_SCALAR = "OPTIMIZE_UNRESOLVED_SCALAR"
"""Refusal (step `optimize`): the plan needs a scalar subquery executed first,
which neither door does yet."""


struct SqlRefusal(Copyable, Movable):
    """Which step refused and why."""

    var step: String
    """One of the `STEP_*` names."""
    var reason: String
    """The step's own message, unchanged."""
    var position: Optional[SqlPosition]
    """Where the SQL text stopped parsing: set by `run_sql` for a refusal of
    step `parse`, `None` for every other step and for every refusal of
    `run_plan`."""

    def __init__(out self, var step: String, var reason: String):
        self.step = step^
        self.reason = reason^
        self.position = None

    def __init__(
        out self,
        var step: String,
        var reason: String,
        var position: Optional[SqlPosition],
    ):
        self.step = step^
        self.reason = reason^
        self.position = position^


struct SqlOutcome(Movable):
    """What `run_sql` and `run_plan` return: the result batches, or the
    refusal."""

    var batches: List[RecordBatch]
    var refusal: Optional[SqlRefusal]

    def __init__(out self):
        self.batches = List[RecordBatch]()
        self.refusal = None

    def __init__(out self, var step: String, var reason: String):
        self.batches = List[RecordBatch]()
        self.refusal = Optional(SqlRefusal(step^, reason^))

    def __init__(
        out self,
        var step: String,
        var reason: String,
        var position: Optional[SqlPosition],
    ):
        self.batches = List[RecordBatch]()
        self.refusal = Optional(SqlRefusal(step^, reason^, position^))

    def ok(self) -> Bool:
        return not self.refusal


def optimize_for_run(var plan: LogicalPlan) raises -> LogicalPlan:
    """The plan that is lowered for `plan`: `optimize`, then each subtree the
    optimized plan repeats held once and every later occurrence a reference to
    it (`plan_cse_eliminate`: a CTE the query reads twice, two equal UNION ALL
    branches), which lowering cuts once (`lowering.cut_shared`).

    Raises:
        OPTIMIZE_UNRESOLVED_SCALAR when the plan needs a scalar subquery
        executed first; an optimizer pass's own error otherwise.
    """
    var deps = ScalarDepTable()
    var optimized = optimize(plan^, OptimizerConfig(), deps)
    if deps.has_requests():
        raise Error(
            String(OPTIMIZE_UNRESOLVED_SCALAR)
            + ": the plan needs a scalar subquery executed first"
        )
    return plan_cse_eliminate(optimized^)


def run_plan_batch[
    R: ScanFsOpener
](
    mut ctx: EngineContext,
    var plan: LogicalPlan,
    var opener: R,
    mut step: String,
    control: RunControl,
) raises -> RecordBatch:
    """Optimize, lower and run `plan` on `ctx` and return the result batch.

    `step` is set to each step's name as the step starts, so a caller that
    catches the raise knows which step refused. The caller has started the
    query (`EngineContext.begin_query`): the footers lowering reads are the
    ones already cached for it. The run polls `control`'s cancel token and
    counts its segments into its progress (`run_lowered_plan_with`); optimize
    and lower do not poll it.

    A context with scan kinds registered (`EngineContext.register_scan_kind`)
    first learns the columns of a scan of such a kind that the plan authored
    with none (`learn_binding_columns`, step `bind`), and after the optimizer
    reads each such scan through its kind (`resolve_plan_binding_leaves`, step
    `execute`) so lowering sees resident batches. Both drive the kind's I/O on
    one reactor built on this thread (`engine_database_reactor`, which a
    thread that drives a runtime refuses with `NestedRuntimeError`). A plan
    with no scan of a registered kind takes neither step and builds none.
    """
    return run_plan_batch(ctx, plan^, opener^, step, control, ArcPointer(UdfBinding()))


def run_plan_batch[
    R: ScanFsOpener
](
    mut ctx: EngineContext,
    var plan: LogicalPlan,
    var opener: R,
    mut step: String,
    control: RunControl,
    udfs: ArcPointer[UdfBinding],
) raises -> RecordBatch:
    """`run_plan_batch` for a plan whose UDF calls name the UDFs `udfs`
    holds, by index: lowering cuts each call with its `UdfRef`, and the run
    calls it on the binding's runtime."""
    # The reactor a scan kind drives its I/O on (`engine_database_reactor`):
    # built on this thread for a plan that reads a scan of a registered kind,
    # and dropped when the run is over.
    var database = Optional[Reactor[NoopSink]]()
    if plan_has_served_open_leaf(plan, ctx.scan_kinds):
        step = String(STEP_BIND)
        database = engine_database_reactor()
        _ = learn_binding_columns(plan, ctx.scan_kinds, database.value())
    step = String(STEP_OPTIMIZE)
    var t_optimize = pt_now()
    var optimized = optimize_for_run(plan^)
    pt_record[PH_OPTIMIZE](t_optimize)
    # The scope holds what the resolve step binds until the run is over; it
    # releases it on the unwind path too.
    var registry = ScanRegistry()
    var scope = registry.open_scan_bind_scope()
    # Gated on a served leaf among the plan's children: the walk refuses an
    # open leaf no registered kind serves (an Iceberg table, which lowering
    # serves itself), so a plan without a served leaf never enters it. A
    # served leaf inside an expression's subquery is not reached here and is
    # refused by name at `lower` (LOWERING_UNCUTTABLE_NODE).
    if plan_has_served_open_leaf(optimized, ctx.scan_kinds):
        step = String(STEP_EXECUTE)
        if not database:
            database = engine_database_reactor()
        var snapshots = List[ResolvedScanSnapshot]()
        _ = resolve_plan_binding_leaves(
            optimized, ctx.scan_kinds, database.value(), registry, snapshots
        )
    step = String(STEP_LOWER)
    var t_lower = pt_now()
    var lowered = lower_for_context(optimized, ctx, udfs[])
    pt_record[PH_LOWER](t_lower)
    step = String(STEP_EXECUTE)
    var batch = run_lowered_plan_with(ctx, lowered^, opener^, control, udfs)
    _ = scope^
    return batch^


def run_plan(mut ctx: EngineContext, var plan: LogicalPlan) -> SqlOutcome:
    """Run the logical plan `plan` on `ctx`, reading the local file system only
    (`run_plan_with` and `LocalOnlyScanFs`)."""
    return run_plan_with(ctx, plan^, LocalOnlyScanFs())


def run_plan(
    mut ctx: EngineContext, var plan: LogicalPlan, udfs: ArcPointer[UdfBinding]
) -> SqlOutcome:
    """`run_plan` of a plan whose UDF calls name the UDFs `udfs` holds."""
    return run_plan_with(ctx, plan^, LocalOnlyScanFs(), udfs)


def run_plan_with[
    R: ScanFsOpener
](mut ctx: EngineContext, var plan: LogicalPlan, var opener: R) -> SqlOutcome:
    """`run_plan_with` of a plan that calls no UDF."""
    return run_plan_with(ctx, plan^, opener^, ArcPointer(UdfBinding()))


def run_plan_with[
    R: ScanFsOpener
](
    mut ctx: EngineContext,
    var plan: LogicalPlan,
    var opener: R,
    udfs: ArcPointer[UdfBinding],
) -> SqlOutcome:
    """Run the logical plan `plan` on `ctx` and return its answer as one batch,
    or the refusal of the step (`optimize`, `lower`, `execute`) that ended it.

    The call is a query of its own: the footer cache is replaced first
    (`EngineContext.begin_query`), so the files the plan names are read as
    they are now. A Parquet scan of a remote store reads through the file
    system `opener` opens on its bucket. Nothing cancels the run. Nothing
    raises.
    """
    return run_plan_with(ctx, plan^, opener^, RunControl(), udfs)


def run_plan_with[
    R: ScanFsOpener
](
    mut ctx: EngineContext,
    var plan: LogicalPlan,
    var opener: R,
    control: RunControl,
) -> SqlOutcome:
    """`run_plan_with` under `control` of a plan that calls no UDF."""
    return run_plan_with(ctx, plan^, opener^, control, ArcPointer(UdfBinding()))


def run_plan_with[
    R: ScanFsOpener
](
    mut ctx: EngineContext,
    var plan: LogicalPlan,
    var opener: R,
    control: RunControl,
    udfs: ArcPointer[UdfBinding],
) -> SqlOutcome:
    """`run_plan_with` under `control`: a cancel on it stops the plan's run at
    its next check, refused at step `execute` with `pipeline_exec`'s cancelled
    error, and the run counts its segments into the control's progress. A plan
    refused before it runs (`optimize`, `lower`) is refused as without a
    control. Nothing raises.
    """
    ctx.begin_query()
    var step = String(STEP_OPTIMIZE)
    try:
        var batch = run_plan_batch(ctx, plan^, opener^, step, control, udfs)
        var outcome = SqlOutcome()
        outcome.batches.append(batch^)
        return outcome^
    except e:
        return SqlOutcome(step^, String(e))


def run_plan_write(
    mut ctx: EngineContext, var plan: LogicalPlan, target: WriteTarget
) -> SqlOutcome:
    """`run_plan_write` reading the local file system only (`LocalOnlyScanFs`)."""
    return run_plan_write(ctx, plan^, target, LocalOnlyScanFs())


def run_plan_write(
    mut ctx: EngineContext,
    var plan: LogicalPlan,
    target: WriteTarget,
    udfs: ArcPointer[UdfBinding],
) -> SqlOutcome:
    """`run_plan_write` of a plan whose UDF calls name the UDFs `udfs`
    holds, reading the local file system only."""
    return run_plan_write(ctx, plan^, target, LocalOnlyScanFs(), udfs)


def run_plan_write[
    R: ScanFsOpener
](
    mut ctx: EngineContext,
    var plan: LogicalPlan,
    target: WriteTarget,
    var opener: R,
) -> SqlOutcome:
    """`run_plan_write` of a plan that calls no UDF."""
    return run_plan_write(ctx, plan^, target, opener^, ArcPointer(UdfBinding()))


def run_plan_write[
    R: ScanFsOpener
](
    mut ctx: EngineContext,
    var plan: LogicalPlan,
    target: WriteTarget,
    var opener: R,
    udfs: ArcPointer[UdfBinding],
) -> SqlOutcome:
    """Run the logical plan `plan` on `ctx` and write its answer to `target`,
    a local Parquet, CSV or newline-delimited JSON file, or, when
    `target.partition_by` is not empty, a Hive-partitioned directory of
    Parquet or CSV files as `COPY ... (PARTITION_BY (...))` writes it
    (`engine_write_partitioned`), answering one batch of one row: the NOT NULL
    BIGINT column `Count` holding the rows written. A CSV file, or each CSV
    file of a tree, is written in the dialect `target.csv` (DuckDB's CSV
    options: delimiter, quote, escape, NULL text, header, date and timestamp
    formats), as `run_sql` writes it for the same COPY; a DATEFORMAT or
    TIMESTAMPFORMAT a column uses and DuckDB refuses is refused at `execute`
    (`CSV_DIALECT_INVALID`), writing nothing.

    The call is a query of its own (`run_plan_with`). The destination and its
    compression are checked first, at step `bind`, so a refused write runs
    nothing and touches no file: `STORAGE_URL_REFUSED` for a path with
    `://`, `COPY_COMPRESSION_UNSUPPORTED` for CSV or JSON with lz4. The plan
    then runs (`optimize`, `lower`, `execute`) and the file is written at step
    `execute`, all or nothing, replacing a file already there; a destination
    that cannot be written (a missing directory, `STORAGE_NOT_FOUND`) is
    refused at `execute`. A partitioned target is also refused at `bind`
    when it is a file or a directory holding anything (`COPY_TARGET_EXISTS`)
    or its parent directory does not exist (`STORAGE_NOT_FOUND`); its
    partition columns are the decoder's to check
    (`plan_wire.PLAN_WIRE_PARTITION_COLUMN_MISSING`). Nothing cancels the run.
    Nothing raises.
    """
    return run_plan_write(ctx, plan^, target, opener^, RunControl(), udfs)


def run_plan_write[
    R: ScanFsOpener
](
    mut ctx: EngineContext,
    var plan: LogicalPlan,
    target: WriteTarget,
    var opener: R,
    control: RunControl,
) -> SqlOutcome:
    """`run_plan_write` under `control` of a plan that calls no UDF."""
    return run_plan_write(ctx, plan^, target, opener^, control, ArcPointer(UdfBinding()))


def run_plan_write[
    R: ScanFsOpener
](
    mut ctx: EngineContext,
    var plan: LogicalPlan,
    target: WriteTarget,
    var opener: R,
    control: RunControl,
    udfs: ArcPointer[UdfBinding],
) -> SqlOutcome:
    """`run_plan_write` under `control`: the plan's run is cancelled and
    counted as `run_plan_with`'s is. A destination refused at `bind` is
    refused as without a control, and a run the cancel stopped writes no file
    or directory; the write, after the run, is not polled. Nothing raises.
    """
    ctx.begin_query()
    var step = String(STEP_BIND)
    var partitioned = len(target.partition_by) > 0
    try:
        check_copy_target(target.path, target.fmt, target.codec)
        if partitioned:
            check_partitioned_target(target.path, target.partition_by)
        var batch = run_plan_batch(ctx, plan^, opener^, step, control, udfs)
        var rows: Int
        if partitioned:
            rows = write_partitioned_result(
                batch^, target.path, target.fmt, target.codec,
                target.partition_by, target.csv,
            )
        else:
            rows = write_copy_result(
                batch^, target.path, target.fmt, target.codec, target.csv
            )
        var outcome = SqlOutcome()
        outcome.batches.append(count_result(rows))
        return outcome^
    except e:
        return SqlOutcome(step^, String(e))
