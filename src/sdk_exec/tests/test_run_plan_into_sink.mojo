# =============================================================================
# run_plan_into_sink: a logical plan's answer fed to a Sink, in slices
# =============================================================================
#
# The plan door's write into a sink that is not a file, held in sdk_exec with
# a recording sink: every call the sink takes (`init_sink` with its first
# column's name, `accept_batch` with the values of its rows, `finish`) and its
# drop are appended to a log the test keeps, so the order of the calls and the
# drop is asserted whole. The plan is built from SQL against a catalog the test
# owns (`plan_from_sql`) over a three-row Parquet file and run on a fresh
# context.
#
# What each test proves:
#   * test_the_answer_reaches_the_sink_in_slices_in_order_and_is_counted: the
#     rows 1, 2, 3 in slices of 2 are `init_sink`, a batch of 1 and 2, a batch
#     of 3, `finish`, then the drop; the answer is the one-row `Count` 3.
#     Catches a slice that is skipped, repeated or out of order, a sink that
#     is not finished or not dropped, and a count of rows not fed.
#   * test_a_slice_size_below_one_feeds_one_row_at_a_time: `rows_per_batch`
#     0 feeds one batch per row. Catches a slice size of 0 taken as is.
#   * test_an_answer_of_no_rows_is_init_and_finish_and_counts_zero: a plan
#     that answers no row gives `init_sink` with its schema and `finish`, no
#     batch, and `Count` 0. Catches a driver that skips the sink when there is
#     no row.
#   * test_a_refusal_by_the_sink_is_step_execute_with_its_message: a sink that
#     refuses `init_sink`, `accept_batch` or `finish` ends the call at step
#     `execute` with its own message unchanged, takes no call after the one it
#     refused, and is dropped. Catches a refusal that is renamed, a call made
#     after a refusal, and a sink that is not dropped.
#   * test_a_cancel_before_the_call_never_reaches_the_sink: a control
#     cancelled before the call refuses it at step `execute` with the
#     cancelled error word for word; the sink takes no call and is dropped.
#   * test_a_cancel_after_the_first_slice_stops_before_the_next: a sink that
#     cancels the control when it takes its first slice (an event of the run,
#     not a timer) takes no other slice and no `finish`, and the call is
#     refused at `execute` with the cancelled error. Catches a cancel that is
#     not looked for between slices.
#   * test_a_cancel_after_the_last_slice_leaves_the_write_standing: the same
#     sink cancelling on the last slice is finished and the call answers
#     `Count` 3. Catches a cancel looked for after the last slice.
#   * test_a_plan_that_cannot_run_never_reaches_the_sink: a plan whose file is
#     gone is refused before the sink takes a call, and the sink is dropped.

from std.memory import ArcPointer
from std.os import remove
from std.testing import TestSuite, assert_equal, assert_false

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.record_batch import RecordBatch
from arrow.schema import Field, RecordBatchBuilder, Schema, SchemaBuilder
from parquet_footers.parquet_footers import ParquetFooters
from parquet_writer.record_batch_writer import (
    write_record_batch_to_parquet_bytes,
)
from pipeline_exec.source_parquet import LocalOnlyScanFs
from plan_ir.logical_plan import LogicalPlan
from runtime_paths import test_tmpdir
from scan_source.sink import Sink
from sdk_exec.engine_context import EngineContext
from sdk_exec.engine_options import EngineOptions
from sdk_exec.engine_plan import STEP_EXECUTE, SqlOutcome
from sdk_exec.engine_plan_sink import run_plan_into_sink
from sdk_exec.run_control import RunControl
from sql.sql_catalog import SqlCatalog
from sql.sql_frontend import plan_from_sql
from sql_parquet_catalog.catalog_tables import register_parquet_table

comptime _CANCELLED = (
    "pipeline_exec: the query was cancelled: the caller cancelled the run"
)

comptime _REFUSE_NONE = 0
comptime _REFUSE_INIT = 1
comptime _REFUSE_BATCH = 2
comptime _REFUSE_FINISH = 3


struct _Log(Movable):
    """The calls a `_RecordingSink` took, in order, and its drop."""

    var events: List[String]

    def __init__(out self):
        self.events = List[String]()


struct _RecordingSink(Sink):
    """A sink that appends every call it takes, and its drop, to `log`. It
    refuses the call `refuse` names, and cancels `control` when it takes its
    `cancel_on_batch`-th batch (counted from 1; 0 never)."""

    var log: ArcPointer[_Log]
    var refuse: Int
    var control: RunControl
    var cancel_on_batch: Int
    var batches: Int

    def __init__(
        out self,
        log: ArcPointer[_Log],
        refuse: Int,
        var control: RunControl,
        cancel_on_batch: Int = 0,
    ):
        self.log = log
        self.refuse = refuse
        self.control = control^
        self.cancel_on_batch = cancel_on_batch
        self.batches = 0

    def init_sink(mut self, schema: Schema) raises:
        self.log[].events.append(String("init ") + schema.field_name(0))
        if self.refuse == _REFUSE_INIT:
            raise Error("the sink refuses init_sink")

    def accept_batch(mut self, var rb: RecordBatch) raises:
        var event = String("batch")
        var values = rb.column_at(0).as_primitive[DType.int64]()
        for i in range(rb.num_rows()):
            event += String(" ") + String(values.get(i))
        self.log[].events.append(event^)
        self.batches += 1
        if self.refuse == _REFUSE_BATCH:
            raise Error("the sink refuses accept_batch")
        if self.batches == self.cancel_on_batch:
            self.control.cancel()

    def finish(mut self) raises:
        self.log[].events.append(String("finish"))
        if self.refuse == _REFUSE_FINISH:
            raise Error("the sink refuses finish")

    def __deinit__(deinit self):
        self.log[].events.append(String("dropped"))


def _options() -> EngineOptions:
    return EngineOptions(worker_count=2)


def _three_row_parquet(path: String) raises -> String:
    """A Parquet file at `path` of one INT64 column `k` holding 1, 2 and 3."""
    var arr = PrimitiveArray[DType.int64].allocate(3)
    for i in range(3):
        arr.set(i, Scalar[DType.int64](i + 1))
    var sb = SchemaBuilder()
    sb.add_field(Field(String("k"), ArrowType.INT64, False))
    var rbb = RecordBatchBuilder()
    rbb.add_column(Column.from_primitive[DType.int64](arr^))
    var bytes = write_record_batch_to_parquet_bytes(rbb.build(sb.build()))
    var fh = open(path, "w")
    fh.write_bytes(Span(bytes))
    fh^.close()
    return path


def _plan(name: String, sql: String) raises -> LogicalPlan:
    """`sql` over the three-row file registered as `three`, bound on a context
    of its own."""
    var catalog = SqlCatalog()
    var footers = ParquetFooters()
    register_parquet_table(
        catalog,
        "three",
        _three_row_parquet(test_tmpdir() + "/" + name),
        footers,
    )
    return plan_from_sql(sql, catalog, footers)


def _all_rows(name: String) raises -> LogicalPlan:
    return _plan(name, String("select k from three order by k"))


def _events(log: ArcPointer[_Log]) -> String:
    """The log's events joined by ` | `."""
    var out = String()
    for i in range(len(log[].events)):
        if i > 0:
            out += " | "
        out += log[].events[i]
    return out^


def _feed(
    var plan: LogicalPlan,
    var sink: _RecordingSink,
    control: RunControl,
    rows_per_batch: Int,
) raises -> SqlOutcome:
    var fresh = EngineContext(_options())
    return run_plan_into_sink(
        fresh, plan^, sink^, LocalOnlyScanFs(), control, rows_per_batch
    )


def _assert_count(outcome: SqlOutcome, rows: Int) raises:
    """`outcome` is one batch of one row: `Count`, holding `rows`."""
    if outcome.refusal:
        ref r = outcome.refusal.value()
        raise Error("refused at " + r.step + ": " + r.reason)
    assert_equal(len(outcome.batches), 1)
    ref batch = outcome.batches[0]
    assert_equal(batch.num_rows(), 1)
    assert_equal(batch.schema.field_name(0), String("Count"))
    assert_equal(
        batch.column_at(0).as_primitive[DType.int64]().get(0), Int64(rows)
    )


def _assert_refused(outcome: SqlOutcome, step: String, reason: String) raises:
    assert_false(outcome.ok(), "the call was not refused")
    assert_equal(len(outcome.batches), 0)
    ref refusal = outcome.refusal.value()
    assert_equal(refusal.step, step)
    assert_equal(refusal.reason, reason)


def test_the_answer_reaches_the_sink_in_slices_in_order_and_is_counted() raises:
    var log = ArcPointer[_Log](_Log())
    var control = RunControl()
    var outcome = _feed(
        _all_rows("into_sink_slices.parquet"),
        _RecordingSink(log, _REFUSE_NONE, control.share()),
        control,
        2,
    )
    _assert_count(outcome, 3)
    assert_equal(
        _events(log), "init k | batch 1 2 | batch 3 | finish | dropped"
    )


def test_a_slice_size_below_one_feeds_one_row_at_a_time() raises:
    var log = ArcPointer[_Log](_Log())
    var control = RunControl()
    var outcome = _feed(
        _all_rows("into_sink_zero.parquet"),
        _RecordingSink(log, _REFUSE_NONE, control.share()),
        control,
        0,
    )
    _assert_count(outcome, 3)
    assert_equal(
        _events(log),
        "init k | batch 1 | batch 2 | batch 3 | finish | dropped",
    )


def test_an_answer_of_no_rows_is_init_and_finish_and_counts_zero() raises:
    var log = ArcPointer[_Log](_Log())
    var control = RunControl()
    var outcome = _feed(
        _plan(
            "into_sink_empty.parquet",
            String("select k from three where k > 5"),
        ),
        _RecordingSink(log, _REFUSE_NONE, control.share()),
        control,
        2,
    )
    _assert_count(outcome, 0)
    assert_equal(_events(log), "init k | finish | dropped")


def test_a_refusal_by_the_sink_is_step_execute_with_its_message() raises:
    var refusals: List[Int] = [_REFUSE_INIT, _REFUSE_BATCH, _REFUSE_FINISH]
    var messages: List[String] = [
        "the sink refuses init_sink",
        "the sink refuses accept_batch",
        "the sink refuses finish",
    ]
    var calls: List[String] = [
        "init k | dropped",
        "init k | batch 1 2 | dropped",
        "init k | batch 1 2 | batch 3 | finish | dropped",
    ]
    for i in range(len(refusals)):
        var log = ArcPointer[_Log](_Log())
        var control = RunControl()
        var outcome = _feed(
            _all_rows("into_sink_refused.parquet"),
            _RecordingSink(log, refusals[i], control.share()),
            control,
            2,
        )
        _assert_refused(outcome, String(STEP_EXECUTE), messages[i])
        assert_equal(_events(log), calls[i])


def test_a_cancel_before_the_call_never_reaches_the_sink() raises:
    var log = ArcPointer[_Log](_Log())
    var control = RunControl()
    control.cancel()
    var outcome = _feed(
        _all_rows("into_sink_cancelled.parquet"),
        _RecordingSink(log, _REFUSE_NONE, control.share()),
        control,
        2,
    )
    _assert_refused(outcome, String(STEP_EXECUTE), String(_CANCELLED))
    assert_equal(_events(log), "dropped")


def test_a_cancel_after_the_first_slice_stops_before_the_next() raises:
    var log = ArcPointer[_Log](_Log())
    var control = RunControl()
    var outcome = _feed(
        _all_rows("into_sink_cancel_first.parquet"),
        _RecordingSink(log, _REFUSE_NONE, control.share(), 1),
        control,
        1,
    )
    _assert_refused(outcome, String(STEP_EXECUTE), String(_CANCELLED))
    assert_equal(_events(log), "init k | batch 1 | dropped")


def test_a_cancel_after_the_last_slice_leaves_the_write_standing() raises:
    var log = ArcPointer[_Log](_Log())
    var control = RunControl()
    var outcome = _feed(
        _all_rows("into_sink_cancel_last.parquet"),
        _RecordingSink(log, _REFUSE_NONE, control.share(), 3),
        control,
        1,
    )
    _assert_count(outcome, 3)
    assert_equal(
        _events(log),
        "init k | batch 1 | batch 2 | batch 3 | finish | dropped",
    )


def test_a_plan_that_cannot_run_never_reaches_the_sink() raises:
    var path = test_tmpdir() + "/into_sink_gone.parquet"
    var plan = _plan(
        "into_sink_gone.parquet", String("select k from three order by k")
    )
    remove(path)
    var log = ArcPointer[_Log](_Log())
    var control = RunControl()
    var outcome = _feed(
        plan^,
        _RecordingSink(log, _REFUSE_NONE, control.share()),
        control,
        2,
    )
    assert_false(outcome.ok(), "a plan whose file is gone was not refused")
    assert_equal(_events(log), "dropped")


def main() raises:
    var suite = TestSuite()
    suite.test[
        test_the_answer_reaches_the_sink_in_slices_in_order_and_is_counted
    ]()
    suite.test[test_a_slice_size_below_one_feeds_one_row_at_a_time]()
    suite.test[test_an_answer_of_no_rows_is_init_and_finish_and_counts_zero]()
    suite.test[test_a_refusal_by_the_sink_is_step_execute_with_its_message]()
    suite.test[test_a_cancel_before_the_call_never_reaches_the_sink]()
    suite.test[test_a_cancel_after_the_first_slice_stops_before_the_next]()
    suite.test[test_a_cancel_after_the_last_slice_leaves_the_write_standing]()
    suite.test[test_a_plan_that_cannot_run_never_reaches_the_sink]()
    suite^.run()
