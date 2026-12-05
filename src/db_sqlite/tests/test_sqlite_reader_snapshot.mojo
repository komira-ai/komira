# One read is one snapshot. SqliteTableReader runs one statement, and SQLite
# keeps that statement's read transaction from its first step until it is
# finalized, so a write committed while the read is part-way through is not
# seen. In WAL mode the writer commits and the reader keeps its snapshot; in
# rollback-journal mode the reader's shared lock holds the writer off until the
# read ends. Every wait is a busy timeout of 0 (an immediate SQLITE_BUSY), so
# nothing waits on a clock.

from std.tempfile import mkdtemp
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue
from db_sqlite import SqliteDatabase, SqliteTableReader

comptime RT = BlockingRuntime[NoopSink]


def _fill(mut db: SqliteDatabase, mut reactor: Reactor[RT.Sink], n: Int) raises:
    _ = db.execute[RT](reactor, "CREATE TABLE t (a INTEGER)", List[DbValue]())
    for i in range(n):
        _ = db.execute[RT](
            reactor,
            String("INSERT INTO t VALUES (") + String(i) + ")",
            List[DbValue](),
        )


def _values(mut r: SqliteTableReader) raises -> String:
    """The rest of the read's values of column `a`, comma-separated."""
    var out = String()
    while True:
        var b = r.next_batch()
        if not b:
            break
        var batch = b.take()
        var col = batch.column_at(0).as_primitive[DType.int64]()
        for i in range(batch.num_rows()):
            if out.byte_length() > 0:
                out += ","
            out += String(col.get(i))
    return out^


def _drain(mut r: SqliteTableReader) raises -> Int:
    var n = 0
    while True:
        var b = r.next_batch()
        if not b:
            break
        n += b.take().num_rows()
    return n


def test_wal_read_keeps_its_snapshot_while_a_writer_commits() raises:
    var path = mkdtemp() + "/wal.db"
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var w = SqliteDatabase(path)
    w.arm_for_concurrent_use[RT](reactor, 0)
    _fill(w, reactor, 5)

    var r = SqliteTableReader(path, table=String("t"), batch_rows=2, busy_timeout_ms=0)
    var first = r.next_batch()
    assert_equal(first.take().num_rows(), 2)
    # The writer commits mid-read (a new last row, and row 4 deleted); WAL
    # lets it, with no wait.
    assert_equal(
        w.execute[RT](reactor, "INSERT INTO t VALUES (100)", List[DbValue]()),
        UInt64(1),
    )
    assert_equal(
        w.execute[RT](reactor, "DELETE FROM t WHERE a = 4", List[DbValue]()),
        UInt64(1),
    )
    # The rest of the read is the table as it was before the write: row 4
    # still there, row 100 not.
    assert_equal(_values(r), "2,3,4")
    # A new read sees the write.
    var again = SqliteTableReader(path, table=String("t"), batch_rows=2, busy_timeout_ms=0)
    assert_equal(_values(again), "0,1,2,3,100")


def test_rollback_journal_writer_waits_for_the_read() raises:
    var path = mkdtemp() + "/journal.db"
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var w = SqliteDatabase(path)
    _fill(w, reactor, 5)
    var mode = w.query_one[RT](reactor, "PRAGMA journal_mode", List[DbValue]())
    assert_equal(mode.get_text(0), "delete")

    var r = SqliteTableReader(path, table=String("t"), batch_rows=2, busy_timeout_ms=0)
    var first = r.next_batch()
    assert_equal(first.take().num_rows(), 2)
    # The read holds its shared lock: the writer cannot commit. Its busy
    # timeout is 0, so it is refused at once instead of waiting.
    var refused = String("<no error>")
    try:
        _ = w.execute[RT](reactor, "INSERT INTO t VALUES (100)", List[DbValue]())
    except e:
        refused = String(e)
    assert_equal(
        refused,
        "execute: step failed for [INSERT INTO t VALUES (100)]: database is"
        " locked (sqlite extended rc=5)",
    )
    assert_equal(_drain(r), 3)
    # The read has ended and released its lock: the same write commits.
    assert_equal(
        w.execute[RT](reactor, "INSERT INTO t VALUES (100)", List[DbValue]()),
        UInt64(1),
    )
    var again = SqliteTableReader(path, table=String("t"), batch_rows=10, busy_timeout_ms=0)
    assert_equal(_drain(again), 6)


def test_dropping_a_reader_mid_read_releases_its_lock() raises:
    var path = mkdtemp() + "/drop.db"
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var w = SqliteDatabase(path)
    _fill(w, reactor, 3)
    var r = SqliteTableReader(path, table=String("t"), batch_rows=1, busy_timeout_ms=0)
    assert_true(Bool(r.next_batch()))
    _ = r^
    assert_equal(
        w.execute[RT](reactor, "INSERT INTO t VALUES (9)", List[DbValue]()),
        UInt64(1),
    )


def test_reader_after_its_end_stays_ended() raises:
    var path = mkdtemp() + "/end.db"
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var w = SqliteDatabase(path)
    _fill(w, reactor, 1)
    var r = SqliteTableReader(path, table=String("t"), batch_rows=1, busy_timeout_ms=0)
    assert_equal(_drain(r), 1)
    assert_false(Bool(r.next_batch()))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
