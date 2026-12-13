# =============================================================================
# engine_plan_sink -- run_plan_into_sink: a logical plan's answer fed to a Sink
# =============================================================================
#
# The route a plan takes when its destination is a table in a database, not a
# file. `run_plan_into_sink` runs the plan as `run_plan_write` does
# (`run_plan_batch`: optimize, lower, execute), then gives the one answer batch
# to the `Sink` it owns: `init_sink` with the batch's schema, `accept_batch`
# once per slice of at most `rows_per_batch` rows, in order, then `finish`, and
# answers one row, the NOT NULL BIGINT column `Count`, holding the rows fed
# (`engine_write.count_result`), as a file write does.
#
# The engine is not streamed: the whole answer is one batch in memory before
# the first slice reaches the sink, as it is before a file write. The slices
# bound what the sink holds in one call and are where a cancel is seen.
#
# The sink is owned by the call and is dropped before the call returns, a
# failed one as a finished one. A sink whose writes are all or nothing (the
# SQLite table sink) rolls back when it is dropped without `finish`, so a
# refusal or a cancel leaves nothing of the write behind.
#
# A cancel is looked for before each slice: the call refuses at step `execute`
# with the error of a cancelled run (`pipeline_exec.run_segment.cancelled_error`,
# whose reason is the control's), as a cancel inside the plan's run is. A
# cancel that comes after the last slice leaves the write standing. Nothing
# raises; a step that refuses ends the call and the outcome names the step
# (`bind`, `optimize`, `lower` or `execute`) and its message unchanged. A sink
# that refuses (`init_sink`, `accept_batch`, `finish`) refuses at step
# `execute` with its own message.
# =============================================================================

from column_kernels.compiler_helpers import materialize_selection_if_present
from arrow.schema import RecordBatch
from containers.slab import Slab
from fs.scan_fs import ScanFsOpener
from morsel.morsel import Morsel, MorselArray, split_record_batch
from pipeline_exec.run_segment import cancelled_error
from plan_ir.logical_plan import LogicalPlan
from scan_source.sink import Sink

from .engine_context import EngineContext
from .engine_plan import STEP_EXECUTE, STEP_OPTIMIZE, SqlOutcome, run_plan_batch
from .engine_write import count_result
from .run_control import RunControl


def _slices_in_order(
    var batch: RecordBatch, rows_per_batch: Int
) raises -> Slab[Morsel]:
    """`batch` cut into slices of at most `rows_per_batch` rows, each a batch of
    its own, the last slice at the back: `Slab.pop` takes the first one first
    when the slices are moved into a slab back to front."""
    var drained = Slab[Morsel]()
    var cut = split_record_batch(batch^, rows_per_batch)
    cut.drain_morsels_into(drained)
    var reversed = Slab[Morsel]()
    while True:
        var m = drained.pop()
        if not m:
            break
        reversed.append(m.take())
    return reversed^


def _feed[
    S: Sink
](
    mut sink: S, var batch: RecordBatch, control: RunControl, rows_per_batch: Int
) raises -> Int:
    """Give `batch` to `sink` in slices and finish it; the rows fed."""
    var rows = batch.num_rows()
    sink.init_sink(batch.schema)
    if rows > 0:
        var slices = _slices_in_order(batch^, rows_per_batch)
        while True:
            var m = slices.pop()
            if not m:
                break
            if control.is_cancelled():
                raise cancelled_error(control.token())
            sink.accept_batch(m.take().take_batch())
    sink.finish()
    return rows


def run_plan_into_sink[
    S: Sink, R: ScanFsOpener
](
    mut ctx: EngineContext,
    var plan: LogicalPlan,
    var sink: S,
    var opener: R,
    control: RunControl,
    rows_per_batch: Int,
) -> SqlOutcome:
    """Run the logical plan `plan` on `ctx` and feed its answer to `sink`, in
    slices of at most `rows_per_batch` rows (at least 1), answering one batch of
    one row: the NOT NULL BIGINT column `Count` holding the rows fed.

    The call is a query of its own (`run_plan_with`). `control` is polled by the
    plan's run and before each slice. `sink` is dropped before the call
    returns. Nothing raises.
    """
    ctx.begin_query()
    var step = String(STEP_OPTIMIZE)
    var answer = Optional[RecordBatch]()
    var failure = Optional[String]()
    try:
        var batch = run_plan_batch(ctx, plan^, opener^, step, control)
        step = String(STEP_EXECUTE)
        var rows = _feed(
            sink,
            materialize_selection_if_present(batch^),
            control,
            max(rows_per_batch, 1),
        )
        answer = Optional(count_result(rows))
    except e:
        failure = Optional(String(e))
    # The sink goes before the answer does: a sink that was not finished rolls
    # its write back as it is dropped.
    _ = sink^
    if failure:
        return SqlOutcome(step^, failure.take())
    var outcome = SqlOutcome()
    outcome.batches.append(answer.take())
    return outcome^
