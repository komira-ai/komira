# komira_plan_stream_run on libkomira: the cancel and the progress of a plan
# run under a caller's run handle. The plan door's twin of test_sql_cancel.
#
# Each plan is bound in this process over the tables of this file's own
# catalog (`plan_from_sql`, the SQL front end, which runs no session's SQL
# door), serialized as a `WirePlanEnvelope` and run on one session of the
# published libkomira, which has no table registered. The answer is an arrow
# Table; a refusal is komira_last_error's text, step and code (`SoRefusal`). A
# run that a cancel stopped answers status -6, and every other refusal -3.
#
# What each test proves (each through libkomira):
#   * test_a_fresh_control_answers_and_counts_every_segment: a plan under a run
#     handle nobody cancelled answers the rows the plan answers without one,
#     and leaves the handle's progress at done == total, total above 0; the
#     context's last error stays empty.
#   * test_a_cancelled_control_raises_the_named_error: under a cancelled run
#     handle the plan is refused with status -6 and exactly `QUERY_CANCELLED:
#     execute: pipeline_exec: the query was cancelled: the caller cancelled the
#     run`; the context records it word for word with step execute and code
#     QUERY_CANCELLED; the run counted its segments and finished none; the
#     session then runs the plan.
#   * test_a_decode_refusal_keeps_its_own_text: bytes that are not a plan,
#     under a cancelled run handle, keep their `decode: ` refusal (status -3,
#     step none), which is not the cancelled text, and nothing is counted.
#   * test_a_lower_refusal_keeps_its_own_text: a plan whose file was removed
#     after it was built, under a cancelled run handle, keeps its `lower: `
#     refusal (status -3) and step lower, which is not the cancelled text.
#   * test_a_cancelled_write_writes_no_file: an envelope with a write target
#     under a cancelled run handle is refused with the named error and
#     creates no file; a destination refused at `bind` (a URL) keeps its own
#     refusal under a cancelled run handle; under a fresh run handle the
#     write answers `Count` 2.
from std.os import remove
from std.os.path import exists
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatchBuilder, SchemaBuilder
from arrow.table import Table
from arrow.write_target import WCOMP_SNAPPY, WFMT_PARQUET, WriteTarget
from komira_plan_harness.door_ffi import DoorRun
from komira_so_door import SoRefusal
from komira_so_session import SoSession
from parquet_footers.parquet_footers import ParquetFooters
from parquet_writer.record_batch_writer import (
    write_record_batch_to_parquet_bytes,
)
from plan_wire import plan_to_bytes, plan_to_bytes_with_write_target
from runtime_paths import test_tmpdir
from sql.sql_catalog import SqlCatalog
from sql.sql_frontend import plan_from_sql
from sql_parquet_catalog.catalog_tables import register_parquet_table

# The values of src/so/abi/komira.tsv.
comptime KOMIRA_ERR_CANCELLED = -6
comptime KOMIRA_ERR_ENGINE = -3
comptime KOMIRA_STEP_NONE = 0
comptime KOMIRA_STEP_BIND = 2
comptime KOMIRA_STEP_LOWER = 4
comptime KOMIRA_STEP_EXECUTE = 5
# The code the library gives a run a cancel stopped, and the text it leads with.
comptime QUERY_CANCELLED = "QUERY_CANCELLED"
# The code the library gives a write to a URL, which leads the text after `bind: `.
comptime STORAGE_URL_REFUSED = "STORAGE_URL_REFUSED"

comptime _CANCELLED = (
    "QUERY_CANCELLED: execute: pipeline_exec: the query was cancelled: the"
    " caller cancelled the run"
)
comptime _QUERY = "select k from three where k >= 2 order by k"


struct _Author(Movable):
    """What a client binds SQL text with: its own catalog and footer reader."""

    var catalog: SqlCatalog
    var footers: ParquetFooters

    def __init__(out self):
        self.catalog = SqlCatalog()
        self.footers = ParquetFooters()

    def register(mut self, name: String, path: String) raises:
        register_parquet_table(self.catalog, name, path, self.footers)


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


def _authoring(name: String) raises -> _Author:
    """An author with the three-row file at `name` registered as `three`."""
    var s = _Author()
    s.register(String("three"), _three_row_parquet(test_tmpdir() + "/" + name))
    return s^


def _plan_bytes(s: _Author) raises -> List[UInt8]:
    """The `WirePlanEnvelope` of `_QUERY` bound against `s`'s catalog."""
    var plan = plan_from_sql(String(_QUERY), s.catalog, s.footers)
    return plan_to_bytes(plan)


def _k(result: Table) raises -> List[Int64]:
    """The first column of every row of `result`, in answer order."""
    var values = List[Int64]()
    for b in range(result.num_chunks()):
        ref batch = result.chunk(b)
        for r in range(batch.num_rows()):
            values.append(batch.column_at(0).as_primitive[DType.int64]().get(r))
    return values^


def _assert_two_and_three(result: Table) raises:
    var got = _k(result)
    assert_equal(len(got), 2)
    assert_equal(got[0], Int64(2))
    assert_equal(got[1], Int64(3))


def _refusal(
    mut s: SoSession, bytes: List[UInt8], control: DoorRun
) raises -> SoRefusal:
    """How the library refuses `bytes` under `control`; raises when it answers."""
    return s.door.refusal(bytes, control)


def test_a_fresh_control_answers_and_counts_every_segment() raises:
    var authoring = _authoring("plan_cancel_fresh.parquet")
    var bytes = _plan_bytes(authoring)
    var s = SoSession.open()
    var control = s.door.new_run()
    var by_control = s.door.run(bytes, control)
    _assert_two_and_three(by_control)
    _assert_two_and_three(s.door.run(bytes))
    var p = control.progress()
    assert_true(p.total > 0)
    assert_equal(p.done, p.total)
    assert_equal(s.last_error().message, String())


def test_a_cancelled_control_raises_the_named_error() raises:
    var authoring = _authoring("plan_cancel_cancelled.parquet")
    var bytes = _plan_bytes(authoring)
    var s = SoSession.open()
    var control = s.door.new_run()
    control.cancel()
    var refusal = _refusal(s, bytes, control)
    assert_equal(refusal.message, String(_CANCELLED))
    assert_equal(refusal.status, KOMIRA_ERR_CANCELLED)
    var p = control.progress()
    assert_true(p.total > 0)
    assert_equal(p.done, 0)
    var last = s.last_error()
    assert_equal(last.message, String(_CANCELLED))
    assert_equal(last.step, KOMIRA_STEP_EXECUTE)
    assert_equal(last.code, String(QUERY_CANCELLED))
    # The session runs the plan next.
    var fresh = s.door.new_run()
    _assert_two_and_three(s.door.run(bytes, fresh))


def test_a_decode_refusal_keeps_its_own_text() raises:
    var s = SoSession.open()
    var control = s.door.new_run()
    control.cancel()
    var garbage = List[UInt8]()
    garbage.append(UInt8(0xFF))
    garbage.append(UInt8(0x00))
    var refusal = _refusal(s, garbage, control)
    assert_true(refusal.message.startswith("decode: "), refusal.message)
    assert_false(refusal.message.startswith(String(QUERY_CANCELLED) + ": "))
    assert_equal(refusal.status, KOMIRA_ERR_ENGINE)
    assert_equal(s.last_error().message, refusal.message)
    assert_equal(s.last_error().step, KOMIRA_STEP_NONE)
    assert_equal(refusal.step, KOMIRA_STEP_NONE)
    assert_equal(control.progress().total, 0)


def test_a_lower_refusal_keeps_its_own_text() raises:
    var name = String("plan_cancel_gone.parquet")
    var authoring = _authoring(name)
    var bytes = _plan_bytes(authoring)
    remove(test_tmpdir() + "/" + name)
    var s = SoSession.open()
    var control = s.door.new_run()
    control.cancel()
    var refusal = _refusal(s, bytes, control)
    var message = refusal.message.copy()
    assert_true(message.startswith("lower: "), message)
    assert_true(message.find(name).or_else(-1) >= 0, message)
    assert_false(message.startswith(String(QUERY_CANCELLED) + ": "))
    assert_equal(refusal.status, KOMIRA_ERR_ENGINE)
    assert_equal(s.last_error().step, KOMIRA_STEP_LOWER)
    assert_equal(refusal.step, KOMIRA_STEP_LOWER)
    assert_equal(control.progress().total, 0)


def _write_bytes(s: _Author, path: String) raises -> List[UInt8]:
    """The envelope of `_QUERY` bound against `s`'s catalog, written to the
    Parquet file `path`."""
    var plan = plan_from_sql(String(_QUERY), s.catalog, s.footers)
    return plan_to_bytes_with_write_target(
        plan, WriteTarget(path, WFMT_PARQUET, WCOMP_SNAPPY)
    )


def test_a_cancelled_write_writes_no_file() raises:
    var authoring = _authoring("plan_cancel_write_src.parquet")
    var dest = test_tmpdir() + "/plan_cancel_write_out.parquet"
    var s = SoSession.open()
    var cancelled = s.door.new_run()
    cancelled.cancel()
    var refusal = _refusal(s, _write_bytes(authoring, dest), cancelled)
    assert_equal(refusal.message, String(_CANCELLED))
    assert_equal(refusal.status, KOMIRA_ERR_CANCELLED)
    assert_equal(s.last_error().step, KOMIRA_STEP_EXECUTE)
    assert_equal(refusal.step, KOMIRA_STEP_EXECUTE)
    assert_false(exists(dest), "a cancelled write created its file")

    var url = _refusal(
        s, _write_bytes(authoring, String("s3://bucket/o.parquet")), cancelled
    )
    assert_true(
        url.message.startswith("bind: " + String(STORAGE_URL_REFUSED)),
        url.message,
    )
    assert_false(url.message.startswith(String(QUERY_CANCELLED) + ": "))
    assert_equal(url.status, KOMIRA_ERR_ENGINE)
    assert_equal(s.last_error().step, KOMIRA_STEP_BIND)
    assert_equal(url.step, KOMIRA_STEP_BIND)

    var control = s.door.new_run()
    var written = s.door.run(_write_bytes(authoring, dest), control)
    assert_equal(written.schema().field_name(0), String("Count"))
    var count = _k(written)
    assert_equal(len(count), 1)
    assert_equal(count[0], Int64(2))
    assert_true(exists(dest), "the write made no file")
    var p = control.progress()
    assert_equal(p.done, p.total)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
