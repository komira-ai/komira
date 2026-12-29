# SqliteTableSink as a `Sink`, without an engine: the rows a finished sink
# wrote (read back through SqliteTableReader), the count `rows()` gives only
# after `finish`, and the refusals of a sink used out of order. Database files
# are made in this run's scratch directory.
#
# What each test proves:
#   * test_a_finished_sink_has_written_its_batches_and_counts_them: two batches
#     given to one sink are in the file after `finish`, in order, and `rows()`
#     is 0 before it and 3 after. Catches a sink that commits too early or
#     late, or counts rows it did not write.
#   * test_a_sink_dropped_before_finish_writes_nothing: a sink that took a
#     batch and was dropped leaves no file when it created it. Catches a sink
#     that commits as it is dropped.
#   * test_a_sink_whose_batch_was_refused_rolls_back_and_removes_its_file_when_dropped:
#     a sink that took one batch and then had `accept_batch` refused (a batch
#     whose column is not the one `init_sink` was given) raises the writer's
#     message word for word, keeps the file while it lives, and leaves no file
#     and no journal once dropped. Catches a refused sink that commits the
#     rows it took, or keeps the file it created, as it is dropped.
#   * test_a_sink_used_before_init_sink_refuses_by_name: `accept_batch` and
#     `finish` before `init_sink` raise `SqliteTableSink: init_sink has not
#     been called`, word for word. Catches a sink that dereferences a writer
#     that was never begun.
#   * test_init_sink_refuses_with_the_writers_message: a CREATE onto a table
#     that exists raises the writer's DATABASE_TABLE_EXISTS message unchanged.
from std.os.path import exists
from std.tempfile import mkdtemp
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.column_builder import ColumnBuilder
from arrow.record_batch import RecordBatch, RecordBatchBuilder
from arrow.schema import Field, Schema, SchemaBuilder
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue
from db_source_sqlite import SqliteTableSink
from db_sqlite import (
    SqliteDatabase,
    SqliteTableReader,
    TABLE_WRITE_CREATE,
)

comptime RT = BlockingRuntime[NoopSink]


def _schema() -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, True))
    return sb.build()


def _batch(first: Int, count: Int) raises -> RecordBatch:
    var ib = ColumnBuilder[DType.int64].with_capacity(count)
    for r in range(count):
        ib.append(Int64(first + r))
    var rbb = RecordBatchBuilder()
    rbb.add_column(ib^.materialize())
    return rbb.build(_schema())


def _ids(path: String) raises -> String:
    var out = String()
    var r = SqliteTableReader(
        path, query="SELECT id FROM t ORDER BY rowid", batch_rows=1000, busy_timeout_ms=0
    )
    while True:
        var b = r.next_batch()
        if not b:
            break
        var batch = b.take()
        var ids = batch.column_at(0).as_primitive[DType.int64]()
        for row in range(batch.num_rows()):
            if out.byte_length() > 0:
                out += ","
            out += String(Int(ids.get(row)))
    return out


def _other_schema() -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field("other", ArrowType.INT64, True))
    return sb.build()


def _other_batch() raises -> RecordBatch:
    var ib = ColumnBuilder[DType.int64].with_capacity(1)
    ib.append(Int64(9))
    var rbb = RecordBatchBuilder()
    rbb.add_column(ib^.materialize())
    return rbb.build(_other_schema())


def _message_of_init(mut sink: SqliteTableSink) -> String:
    try:
        sink.init_sink(_schema())
    except e:
        return String(e)
    return String()


def test_a_finished_sink_has_written_its_batches_and_counts_them() raises:
    var path = mkdtemp() + "/sink.db"
    var sink = SqliteTableSink(path, String("t"), TABLE_WRITE_CREATE, 0)
    sink.init_sink(_schema())
    sink.accept_batch(_batch(1, 2))
    sink.accept_batch(_batch(3, 1))
    assert_equal(sink.rows(), 0)
    sink.finish()
    assert_equal(sink.rows(), 3)
    assert_equal(_ids(path), String("1,2,3"))


def test_a_sink_dropped_before_finish_writes_nothing() raises:
    var path = mkdtemp() + "/dropped.db"
    var sink = SqliteTableSink(path, String("t"), TABLE_WRITE_CREATE, 0)
    sink.init_sink(_schema())
    sink.accept_batch(_batch(1, 2))
    assert_true(exists(path), "the open write has no file")
    _ = sink^
    assert_false(exists(path), "a dropped sink left the file it created")


def test_a_sink_whose_batch_was_refused_rolls_back_and_removes_its_file_when_dropped() raises:
    var path = mkdtemp() + "/refused.db"
    var sink = SqliteTableSink(path, String("t"), TABLE_WRITE_CREATE, 0)
    sink.init_sink(_schema())
    sink.accept_batch(_batch(1, 2))
    var refused = String("<no error>")
    try:
        sink.accept_batch(_other_batch())
    except e:
        refused = String(e)
    assert_equal(
        refused,
        String("SqliteTableWriter: a batch for sqlite:")
        + path
        + String(" table=t does not hold the columns and types begin was")
        + String(" given"),
    )
    assert_true(exists(path), "the refused write has no file while it lives")
    _ = sink^
    assert_false(exists(path), "a refused, dropped sink left the file it created")
    assert_false(exists(path + "-journal"), "a refused sink left its journal")


def test_a_sink_used_before_init_sink_refuses_by_name() raises:
    var sink = SqliteTableSink(mkdtemp() + "/unused.db", String("t"), TABLE_WRITE_CREATE, 0)
    var want = String("SqliteTableSink: init_sink has not been called")
    var accepted = String()
    try:
        sink.accept_batch(_batch(1, 1))
    except e:
        accepted = String(e)
    assert_equal(accepted, want)
    var finished = String()
    try:
        sink.finish()
    except e:
        finished = String(e)
    assert_equal(finished, want)


def test_init_sink_refuses_with_the_writers_message() raises:
    var path = mkdtemp() + "/exists.db"
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var db = SqliteDatabase(path)
    _ = db.execute[RT](reactor, "CREATE TABLE t (id INTEGER)", List[DbValue]())
    var sink = SqliteTableSink(path, String("t"), TABLE_WRITE_CREATE, 0)
    assert_equal(
        _message_of_init(sink),
        String("DATABASE_TABLE_EXISTS: write sqlite:")
        + path
        + String(" table=t: the table already exists"),
    )


def main() raises:
    var suite = TestSuite()
    suite.test[test_a_finished_sink_has_written_its_batches_and_counts_them]()
    suite.test[test_a_sink_dropped_before_finish_writes_nothing]()
    suite.test[test_a_sink_whose_batch_was_refused_rolls_back_and_removes_its_file_when_dropped]()
    suite.test[test_a_sink_used_before_init_sink_refuses_by_name]()
    suite.test[test_init_sink_refuses_with_the_writers_message]()
    suite^.run()
