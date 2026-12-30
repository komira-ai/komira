# One open is one statement: it reads the database as it is when the open
# starts (a commit made through a second connection between the build and the
# open is seen, in rollback-journal and WAL mode), it holds no lock once it
# has returned, and a database another connection holds an exclusive lock on
# fails the open with DATABASE_BUSY at once (the busy timeout is 0, so nothing
# waits on a clock).

from std.sys.info import CompilationTarget
from std.tempfile import mkdtemp
from std.testing import TestSuite, assert_equal

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue
from db_source_sqlite import sqlite_query_resolver, sqlite_table_resolver
from db_sqlite import SqliteDatabase
from morsel.scan_morsel_resolver import ErasedScanMorselResolver, ScanRequest
from scan_source.scan_binding import ScanBinding
from scan_source.scan_params import ScanParams

comptime RT = BlockingRuntime[NoopSink]


def _reactor() raises -> Reactor[NoopSink]:
    """A reactor for the calling thread: epoll on Linux, kqueue on macOS."""
    comptime backend = (
        BACKEND_KQUEUE if CompilationTarget.is_macos() else BACKEND_EPOLL
    )
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), backend)


def _fill(
    mut db: SqliteDatabase, mut reactor: Reactor[RT.Sink], n: Int
) raises:
    _ = db.execute[RT](reactor, "CREATE TABLE t (a INTEGER)", List[DbValue]())
    for i in range(n):
        _ = db.execute[RT](
            reactor,
            String("INSERT INTO t VALUES (") + String(i) + ")",
            List[DbValue](),
        )


def _table_params(path: String) -> ScanParams:
    var p = ScanParams()
    p.put_str("path", String(path))
    p.put_str("table", "t")
    return p^


def _query_params(path: String) -> ScanParams:
    var p = ScanParams()
    p.put_str("path", String(path))
    p.put_str("query", "SELECT a FROM t")
    return p^


def _values(opened_rows: Int, r: ErasedScanMorselResolver, b: ScanBinding) raises -> String:
    var reactor = _reactor()
    var opened = r.open_scan(ScanRequest(b.copy()), reactor)
    assert_equal(opened.num_rows(), opened_rows)
    var out = String()
    for k in range(opened.num_batches()):
        ref batch = opened.batches[][k]
        var col = batch.column_at(0).as_primitive[DType.int64]()
        for i in range(batch.num_rows()):
            if out.byte_length() > 0:
                out += ","
            out += String(col.get(i))
    return out^


def _open_error(r: ErasedScanMorselResolver, b: ScanBinding) -> String:
    try:
        var reactor = _reactor()
        _ = r.open_scan(ScanRequest(b.copy()), reactor)
    except e:
        return String(e)
    return String("<no error>")


def test_a_commit_between_build_and_open_is_seen_in_journal_mode() raises:
    var path = mkdtemp() + "/journal.db"
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var w = SqliteDatabase(path)
    _fill(w, reactor, 3)
    var r = sqlite_table_resolver(0)
    var b = r.build_binding(_table_params(path))
    assert_equal(_values(3, r, b), "0,1,2")
    _ = w.execute[RT](reactor, "INSERT INTO t VALUES (100)", List[DbValue]())
    assert_equal(_values(4, r, b), "0,1,2,100")


def test_a_commit_between_build_and_open_is_seen_in_wal_mode() raises:
    var path = mkdtemp() + "/wal.db"
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var w = SqliteDatabase(path)
    w.arm_for_concurrent_use[RT](reactor, 0)
    _fill(w, reactor, 3)
    var r = sqlite_table_resolver(0)
    var b = r.build_binding(_table_params(path))
    _ = w.execute[RT](reactor, "INSERT INTO t VALUES (100)", List[DbValue]())
    _ = w.execute[RT](reactor, "DELETE FROM t WHERE a = 0", List[DbValue]())
    assert_equal(_values(3, r, b), "1,2,100")


def test_an_open_holds_no_lock_once_it_has_returned() raises:
    """The statement is drained and finalized inside the open, so a writer
    with no busy timeout commits straight after it, in journal mode."""
    var path = mkdtemp() + "/release.db"
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var w = SqliteDatabase(path)
    _fill(w, reactor, 3)
    var r = sqlite_table_resolver(0)
    var b = r.build_binding(_table_params(path))
    var opened = r.open_scan(ScanRequest(b.copy()), reactor)
    assert_equal(
        w.execute[RT](reactor, "INSERT INTO t VALUES (100)", List[DbValue]()),
        UInt64(1),
    )
    assert_equal(opened.num_rows(), 3, "the batches show the table as read")
    var later = sqlite_query_resolver(0)
    var qb = later.build_binding(_query_params(path))
    assert_equal(_values(4, later, qb), "0,1,2,100")


def test_a_build_holds_no_lock_once_it_has_returned() raises:
    var path = mkdtemp() + "/build.db"
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var w = SqliteDatabase(path)
    _fill(w, reactor, 1)
    var r = sqlite_table_resolver(0)
    var b = r.build_binding(_table_params(path))
    assert_equal(
        w.execute[RT](reactor, "INSERT INTO t VALUES (100)", List[DbValue]()),
        UInt64(1),
    )
    assert_equal(b.schema.num_columns(), 1)


def test_an_exclusive_lock_held_elsewhere_is_busy_at_build_and_at_open() raises:
    var path = mkdtemp() + "/locked.db"
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var w = SqliteDatabase(path)
    _fill(w, reactor, 2)
    var r = sqlite_table_resolver(0)
    var b = r.build_binding(_table_params(path))
    _ = w.execute[RT](reactor, "BEGIN EXCLUSIVE", List[DbValue]())
    var busy = (
        String("DATABASE_BUSY: read sqlite:")
        + path
        + " table=t: the database stayed locked past the busy timeout of 0 ms"
    )
    assert_equal(_open_error(r, b), busy)
    var build_message = String("<no error>")
    try:
        _ = r.build_binding(_table_params(path))
    except e:
        build_message = String(e)
    assert_equal(build_message, busy)

    var q = sqlite_query_resolver(0)
    var query_message = String("<no error>")
    try:
        _ = q.build_binding(_query_params(path))
    except e:
        query_message = String(e)
    assert_equal(
        query_message,
        String("DATABASE_BUSY: read sqlite:")
        + path
        + ": the database stayed locked past the busy timeout of 0 ms",
    )
    w.rollback[RT](reactor)
    assert_equal(_values(2, r, b), "0,1")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
