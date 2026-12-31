# plan_result under a caller's RunControl: the cancel and progress behind
# komira_plan_stream_run, on values.
#
# Each plan is built by hand (a scan of a three-row Parquet file, a filter and
# a sort), serialized as a `WirePlanEnvelope` and run by `plan_result` on a
# fresh session that has bound nothing.
#
# What each test proves:
#   * test_a_fresh_control_answers_and_counts_every_segment: a plan under a
#     control nobody cancelled answers the rows `plan_result` answers without
#     one, and leaves the control's progress at done == total, total above 0.
#   * test_a_cancelled_control_raises_the_named_error: under a cancelled
#     control the plan raises exactly `QUERY_CANCELLED: execute:
#     pipeline_exec: the query was cancelled: the caller cancelled the run`,
#     which is_cancelled_error accepts; the session records it word for word
#     with step execute and code QUERY_CANCELLED; the run counted its
#     segments and finished none; the session then runs the plan.
#   * test_a_decode_refusal_keeps_its_own_text: bytes that are not a plan,
#     under a cancelled control, keep their `decode: ` refusal (step none),
#     which is_cancelled_error refuses, and nothing is counted.
#   * test_a_lower_refusal_keeps_its_own_text: a plan whose file was removed
#     after it was built, under a cancelled control, keeps its `lower: `
#     refusal and step lower, which is_cancelled_error refuses.
#   * test_a_cancelled_write_writes_no_file: an envelope with a write target
#     under a cancelled control raises the named error and creates no file;
#     a destination refused at `bind` (a URL) keeps its own refusal under a
#     cancelled control; under a fresh control the write answers `Count` 2.
#   * test_is_cancelled_error_reads_only_the_prefix: is_cancelled_error
#     accepts a text only when it starts with exactly `QUERY_CANCELLED: `; it
#     refuses the bare code, the code run into the next word, the engine's
#     cancel text without the code, the code after another step's prefix, and
#     the empty text.
from std.os import remove
from std.os.path import exists
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatchBuilder, Schema, SchemaBuilder
from arrow.write_target import WCOMP_SNAPPY, WFMT_PARQUET, WriteTarget
from parquet_writer.record_batch_writer import (
    write_record_batch_to_parquet_bytes,
)
from plan_expr.expr import BIN_GE, Expr
from plan_expr.scalar_value import ScalarValue
from plan_ir.logical_plan import LogicalPlan
from plan_wire import plan_to_bytes, plan_to_bytes_with_write_target
from runtime_paths import test_tmpdir
from scan_source.parquet_source import ParquetSource
from scan_source.source_variant import SourceVariant
from sdk_exec.arrow_result import ArrowResult
from sdk_exec.engine_write import STORAGE_URL_REFUSED
from sdk_exec.run_control import RunControl

from so import (
    KOMIRA_STEP_BIND,
    KOMIRA_STEP_EXECUTE,
    KOMIRA_STEP_LOWER,
    KOMIRA_STEP_NONE,
    QUERY_CANCELLED,
    STEP_DECODE,
    Session,
    is_cancelled_error,
    plan_result,
)

comptime _CANCELLED = (
    "QUERY_CANCELLED: execute: pipeline_exec: the query was cancelled: the"
    " caller cancelled the run"
)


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


def _k_schema() raises -> Schema:
    """The one INT64 column `k`."""
    var sb = SchemaBuilder()
    sb.add_field(Field(String("k"), ArrowType.INT64, False))
    return sb.build()


def _plan(name: String) raises -> LogicalPlan:
    """The plan of `select k from <the three-row file `name`> where k >= 2
    order by k`: a scan, a filter and a sort."""
    var path = _three_row_parquet(test_tmpdir() + "/" + name)
    var scan = LogicalPlan.scan_from_source(
        SourceVariant(ParquetSource(path, _k_schema())), _k_schema()
    )
    var filtered = LogicalPlan.filter(
        Expr.binary(
            BIN_GE, Expr.col_ref("k"), Expr.literal(ScalarValue.from_int(2))
        ),
        scan^,
    )
    var keys = List[String]()
    keys.append(String("k"))
    var descending = List[Bool]()
    descending.append(False)
    return LogicalPlan.sort(keys^, descending^, filtered^)


def _k(result: ArrowResult) raises -> List[Int64]:
    """The first column of every row of `result`, in answer order."""
    var values = List[Int64]()
    for b in range(len(result.batches)):
        ref batch = result.batches[b]
        for r in range(batch.num_rows()):
            values.append(batch.column_at(0).as_primitive[DType.int64]().get(r))
    return values^


def _assert_two_and_three(result: ArrowResult) raises:
    var got = _k(result)
    assert_equal(len(got), 2)
    assert_equal(got[0], Int64(2))
    assert_equal(got[1], Int64(3))


def _message_of(
    mut s: Session, var bytes: List[UInt8], control: RunControl
) -> String:
    """The message `plan_result` raises for `bytes` under `control`, or empty
    when it answers."""
    try:
        _ = plan_result(s, bytes^, control)
    except e:
        return String(e)
    return String()


def test_a_fresh_control_answers_and_counts_every_segment() raises:
    var bytes = plan_to_bytes(_plan("plan_cancel_fresh.parquet"))
    var s = Session()
    var control = RunControl()
    var by_control = plan_result(s, bytes.copy(), control)
    _assert_two_and_three(by_control)
    _assert_two_and_three(plan_result(s, bytes^))
    var p = control.snapshot()
    assert_true(p.total > 0)
    assert_equal(p.done, p.total)
    assert_equal(s.last_error(), String())


def test_a_cancelled_control_raises_the_named_error() raises:
    var bytes = plan_to_bytes(_plan("plan_cancel_cancelled.parquet"))
    var s = Session()
    var control = RunControl()
    control.cancel()
    var message = _message_of(s, bytes.copy(), control)
    assert_equal(message, String(_CANCELLED))
    assert_true(is_cancelled_error(message))
    var p = control.snapshot()
    assert_true(p.total > 0)
    assert_equal(p.done, 0)
    assert_equal(s.last_error(), String(_CANCELLED))
    assert_equal(s.last_error_step(), KOMIRA_STEP_EXECUTE)
    assert_equal(s.last_error_code(), String("QUERY_CANCELLED"))
    # The session runs the plan next.
    _assert_two_and_three(plan_result(s, bytes^, RunControl()))


def test_a_decode_refusal_keeps_its_own_text() raises:
    var s = Session()
    var control = RunControl()
    control.cancel()
    var garbage = List[UInt8]()
    garbage.append(UInt8(0xFF))
    garbage.append(UInt8(0x00))
    var message = _message_of(s, garbage^, control)
    assert_true(message.startswith(String(STEP_DECODE) + ": "), message)
    assert_false(is_cancelled_error(message))
    assert_equal(s.last_error(), message)
    assert_equal(s.last_error_step(), KOMIRA_STEP_NONE)
    assert_equal(control.snapshot().total, 0)


def test_a_lower_refusal_keeps_its_own_text() raises:
    var name = String("plan_cancel_gone.parquet")
    var bytes = plan_to_bytes(_plan(name))
    remove(test_tmpdir() + "/" + name)
    var s = Session()
    var control = RunControl()
    control.cancel()
    var message = _message_of(s, bytes^, control)
    assert_true(message.startswith("lower: "), message)
    assert_true(message.find(name).or_else(-1) >= 0, message)
    assert_false(is_cancelled_error(message))
    assert_equal(s.last_error_step(), KOMIRA_STEP_LOWER)
    assert_equal(control.snapshot().total, 0)


def _write_bytes(name: String, path: String) raises -> List[UInt8]:
    """The envelope of the plan over the three-row file `name`, written to the
    Parquet file `path`."""
    return plan_to_bytes_with_write_target(
        _plan(name), WriteTarget(path, WFMT_PARQUET, WCOMP_SNAPPY)
    )


def test_a_cancelled_write_writes_no_file() raises:
    var source = String("plan_cancel_write_src.parquet")
    var dest = test_tmpdir() + "/plan_cancel_write_out.parquet"
    var s = Session()
    var cancelled = RunControl()
    cancelled.cancel()
    var message = _message_of(s, _write_bytes(source, dest), cancelled)
    assert_equal(message, String(_CANCELLED))
    assert_equal(s.last_error_step(), KOMIRA_STEP_EXECUTE)
    assert_false(exists(dest), "a cancelled write created its file")

    var url = _message_of(
        s, _write_bytes(source, String("s3://bucket/o.parquet")), cancelled
    )
    assert_true(url.startswith("bind: " + String(STORAGE_URL_REFUSED)), url)
    assert_false(is_cancelled_error(url))
    assert_equal(s.last_error_step(), KOMIRA_STEP_BIND)

    var control = RunControl()
    var written = plan_result(s, _write_bytes(source, dest), control)
    assert_equal(written.schema.field_name(0), String("Count"))
    var count = _k(written)
    assert_equal(len(count), 1)
    assert_equal(count[0], Int64(2))
    assert_true(exists(dest), "the write made no file")
    assert_equal(control.snapshot().done, control.snapshot().total)


def test_is_cancelled_error_reads_only_the_prefix() raises:
    assert_equal(String(QUERY_CANCELLED), String("QUERY_CANCELLED"))
    assert_true(is_cancelled_error(String("QUERY_CANCELLED: execute: x")))
    assert_false(is_cancelled_error(String("QUERY_CANCELLED")))
    assert_false(is_cancelled_error(String("QUERY_CANCELLEDexecute")))
    assert_false(
        is_cancelled_error(
            String("execute: pipeline_exec: the query was cancelled")
        )
    )
    assert_false(is_cancelled_error(String("bind: QUERY_CANCELLED: x")))
    assert_false(is_cancelled_error(String("")))


def main() raises:
    var suite = TestSuite()
    suite.test[test_a_fresh_control_answers_and_counts_every_segment]()
    suite.test[test_a_cancelled_control_raises_the_named_error]()
    suite.test[test_a_decode_refusal_keeps_its_own_text]()
    suite.test[test_a_lower_refusal_keeps_its_own_text]()
    suite.test[test_a_cancelled_write_writes_no_file]()
    suite.test[test_is_cancelled_error_reads_only_the_prefix]()
    suite^.run()
