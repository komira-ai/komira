# A Postgres scan and an S3 read through the plan door of one session, on an
# engine whose workers mark their threads as ones that drive a runtime
# (docs/design/work_stealing_runtime.md, "A library never picks or starts a
# runtime", step 15 of "Order of work").
#
# Every worker of the engine's `PerCoreAsyncRuntime` marks its thread when it
# starts, so a library that started a `BlockingRuntime` of its own on one
# would fail there with `NestedRuntimeError`. Neither read starts one: the
# Postgres kind drives its connections on the reactor `run_plan_batch` builds
# on the thread that runs the plan (`engine_database_reactor`), and each
# worker's S3 store, built on the worker on its first read, sends on a reactor
# from the factory libkomira passes (`engine_reactor`). The test runs both
# plans on one session and then asks the same engine's workers whether they
# are marked.
#
# The server is the fake Postgres (loopback, port 0, TLS in `require` mode):
# the session is made and driven on the fake's client thread, the thread that
# runs the plans. The S3 store is the fake S3 (objects in memory, no socket),
# bound on the session as `trips` with a sealed AwsKeys credential. Nothing
# waits on time: each plan returns when its answer is whole, and the probe's
# dispatch returns at its barrier.
#
# What the test proves:
#   * test_a_postgres_scan_and_an_s3_read_finish_on_marked_engine_workers: a
#     plan that scans the Postgres table `public.t` (columns learned by the
#     engine's probe) answers its three rows, with the open's connection
#     having sent BEGIN, the describe, the pages statement, the COPY and
#     COMMIT; a plan of the bound S3 glob answers both objects' rows; neither
#     raises; and every task dispatched to the engine's workers afterwards
#     finds its thread marked, on a thread other than the one that ran the
#     plans. Catches an engine whose workers are not marked, and a Postgres or
#     S3 read that starts a runtime on a marked worker.

from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import (
    Field,
    RecordBatch,
    RecordBatchBuilder,
    Schema,
    SchemaBuilder,
)
from async_api.worker_pool_traits import KeepAlive, Segment
from async_rt.cancellation.token import CancellationToken
from async_rt.runtime.nested_runtime import thread_drives_runtime
from aws_core import FixedClock
from db_source_postgres import postgres_table_binding
from db_source_postgres.postgres_sql import (
    pg_copy_table_split_sql,
    pg_table_pages_sql,
)
from libc.posix import _thread_self
from objectstore_gcs import FakeGcsStorageBackend
from parquet_writer.record_batch_writer import (
    write_record_batch_to_parquet_bytes,
)
from plan_ir.logical_plan import LogicalPlan
from plan_proto.bound_source import (
    AddressingStyleWire,
    WireBoundSource,
    WireFileSource,
    WireSourceAccess,
)
from plan_wire import plan_to_bytes
from proto_codec import encode_proto
from scan_source.source_variant import SourceVariant
from sdk_exec.arrow_result import ArrowResult

from komira_test_fake_azure import FakeAzureConnector
from komira_test_fake_postgres import (
    FakePgClient,
    FakePgColumn,
    FakePgCopy,
    FakePgParse,
    FakePgQuery,
    FakePgRow,
    FakePgScript,
    FakePgValue,
    run_fake_postgres,
)
from komira_test_fake_s3 import FakeS3Connector
from so import (
    KOMIRA_BIND_SESSION,
    KOMIRA_CRED_AWS_KEYS,
    KOMIRA_CRED_PASSWORD,
    KOMIRA_FIELD_KEY_ID,
    KOMIRA_FIELD_PASSWORD,
    KOMIRA_FIELD_SECRET,
    KOMIRA_FIELD_USER,
    GcsAccess,
    Session,
    StoreConnectors,
    bind_source_with,
    plan_result_with,
)

comptime _Connectors = StoreConnectors[
    FakeS3Connector, FakeAzureConnector, FakeGcsStorageBackend, FixedClock
]

comptime _PG_CRED = "uri.3f9a0c1d2b7e4a51"
comptime _PG_USER = "komira"
comptime _PG_PASSWORD = "pw-marker-7c1e"
comptime _BEGIN = "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY"
comptime _COMMIT = "COMMIT"
comptime _SELECT = 'SELECT * FROM "public"."t"'
comptime _KEY_ID = "AKIDRIGHT"
comptime _SECRET = "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"
comptime _S3_ENDPOINT = "http://127.0.0.1:9000"
comptime _PROBE_TASKS = 8


# ---- the S3 objects ----------------------------------------------------------


def _batch(first: Int, n: Int) raises -> RecordBatch:
    """Rows id = first .. first + n - 1."""
    var ids = PrimitiveArray[DType.int64].allocate(n)
    for i in range(n):
        ids.set(i, Int64(first + i))
    var sb = SchemaBuilder()
    var rb = RecordBatchBuilder()
    sb.add_field(Field("id", ArrowType.INT64, False))
    rb.add_column(Column.from_primitive[DType.int64](ids^))
    return rb.build(sb.build())


def _mk_s3() raises -> FakeS3Connector:
    """Bucket `lake`: t/a.parquet (40 rows from id 0, in row groups of 7) and
    t/b.parquet (9 rows from id 100); requests must be signed with
    AKIDRIGHT."""
    var c = FakeS3Connector(key_id=_KEY_ID)
    c.seed_bytes(
        "t/a.parquet", write_record_batch_to_parquet_bytes(_batch(0, 40), max_rows_per_rg=7)
    )
    c.seed_bytes(
        "t/b.parquet", write_record_batch_to_parquet_bytes(_batch(100, 9), max_rows_per_rg=4)
    )
    return c^


def _mk_azure() raises -> FakeAzureConnector:
    """An empty store: no plan here reads az://."""
    return FakeAzureConnector()


def _mk_gcs(access: GcsAccess) raises -> FakeGcsStorageBackend:
    """An empty bucket: no plan here reads gs://."""
    return FakeGcsStorageBackend()


def _connectors() -> _Connectors:
    return _Connectors(
        _mk_s3, _mk_s3, _mk_azure, _mk_azure, _mk_gcs, FixedClock(1790000000)
    )


# ---- the Postgres server -----------------------------------------------------


def _copy_sql() -> String:
    """The COPY of the table's one split: every column, no row limit."""
    var names = List[String]()
    names.append(String("id"))
    return pg_copy_table_split_sql("public", "t", names, 0, -1)


def _script() -> FakePgScript:
    """Table `public.t` (id int8) of three rows, 1000 to 1002, in one split:
    the probe's describe, the open's pages statement and its COPY."""
    var script = FakePgScript(
        String(_PG_USER), String(_PG_PASSWORD), String("crm"), connections=2
    )
    var cols = List[FakePgColumn]()
    cols.append(FakePgColumn("id", 20))
    script.add_parse(FakePgParse.with_columns(String(_SELECT), cols^))
    var pages = FakePgQuery(pg_table_pages_sql("public", "t"), ["relkind", "relpages"])
    pages.add_row([Optional(String("r")), Optional(String("0"))])
    script.add_query(pages^)
    var copy = FakePgCopy(_copy_sql(), 1)
    for id in range(1000, 1003):
        var row = FakePgRow()
        row.add(FakePgValue.int8(Int64(id)))
        copy.add_row(row)
    script.add_copy(copy^)
    return script^


# ---- the session and its plans -----------------------------------------------


def _seal(mut s: Session) raises:
    """The Postgres login under the name the plan carries, and AwsKeys
    `s3-etl`."""
    var pg = s.credentials.add(KOMIRA_CRED_PASSWORD, String(_PG_CRED))
    s.credentials.set(pg, KOMIRA_FIELD_USER, String(_PG_USER).as_bytes())
    s.credentials.set(pg, KOMIRA_FIELD_PASSWORD, String(_PG_PASSWORD).as_bytes())
    s.credentials.seal(pg, KOMIRA_BIND_SESSION)
    var aws = s.credentials.add(KOMIRA_CRED_AWS_KEYS, String("s3-etl"))
    s.credentials.set(aws, KOMIRA_FIELD_KEY_ID, String(_KEY_ID).as_bytes())
    s.credentials.set(aws, KOMIRA_FIELD_SECRET, String(_SECRET).as_bytes())
    s.credentials.seal(aws, KOMIRA_BIND_SESSION)


def _bind_s3(mut s: Session) raises:
    """`trips`: the glob s3://lake/t/*.parquet, read with `s3-etl`."""
    var access = WireSourceAccess(
        String("s3-etl"),
        String(_S3_ENDPOINT),
        String("us-east-1"),
        AddressingStyleWire(0),
        String(""),
    )
    var files = WireFileSource(
        String("s3://lake/t/*.parquet"), Optional[WireSourceAccess](access^), False
    )
    bind_source_with(
        s,
        "trips",
        encode_proto(WireBoundSource(1, Optional[WireFileSource](files^))),
        KOMIRA_BIND_SESSION,
        _connectors(),
    )


def _postgres_plan_bytes(port: UInt16) raises -> List[UInt8]:
    """A scan of `public.t` authored with no columns: the engine's probe
    learns them."""
    var binding = postgres_table_binding(
        "127.0.0.1", Int64(port), "crm", "require", "public", "t",
        String(_PG_CRED), Schema(),
    )
    return plan_to_bytes(
        LogicalPlan.scan_from_source(SourceVariant.from_binding(binding^), Schema())
    )


def _s3_plan_bytes(s: Session) raises -> List[UInt8]:
    """A scan of the source bound as `trips`, carrying the name; the glob has
    no Hive partition columns, so the source's schema is the scan's."""
    var source = s.bound_sources.source_of("trips")
    source.bound_source = String("trips")
    var schema = source.schema()
    return plan_to_bytes(
        LogicalPlan.scan_from_source(SourceVariant(source^), schema^)
    )


def _ints(result: ArrowResult) raises -> List[Int]:
    """Column 0 of every batch, sorted ascending."""
    var out = List[Int]()
    for b in range(len(result.batches)):
        ref batch = result.batches[b]
        var a = batch.column_at(0).as_primitive[DType.int64]()
        for i in range(batch.num_rows()):
            out.append(Int(a.get(i)))
    for i in range(1, len(out)):
        var j = i
        while j > 0 and out[j - 1] > out[j]:
            out.swap_elements(j - 1, j)
            j -= 1
    return out^


# ---- the probe of the engine's workers ---------------------------------------


struct _Marks(KeepAlive, Movable, Deinitable):
    """One slot per task: task `task_id` writes only its own."""

    var marked: List[Bool]
    var thread: List[UInt64]

    def __init__(out self, n: Int):
        self.marked = List[Bool](length=n, fill=False)
        self.thread = List[UInt64](length=n, fill=UInt64(0))


@fieldwise_init
struct _Probe(Segment, Deinitable):
    """Records whether its thread drives a runtime, and the thread."""

    var _pad: Int

    def execute[S: KeepAlive](
        mut self, mut state: S, worker_id: Int32, task_id: Int64
    ) raises:
        _ = worker_id
        # SAFETY: the one call site binds S to _Marks (run_with_state[_Marks,
        # _Probe]); `state` is the caller's _Marks, alive for the dispatch,
        # and this shard writes only the slots of its own task_id.
        var marks = Pointer(to=state).unsafe_bitcast[_Marks]()
        marks[].marked[Int(task_id)] = thread_drives_runtime()
        marks[].thread[Int(task_id)] = _thread_self()


# ---- the run -----------------------------------------------------------------


struct _Body(FakePgClient):
    """The client side: one session that runs the Postgres plan, then the S3
    plan, then probes its engine's workers."""

    var postgres: List[Int]
    var s3: List[Int]
    var error: String
    var plan_thread: UInt64
    var marks: _Marks

    def __init__(out self):
        self.postgres = List[Int]()
        self.s3 = List[Int]()
        self.error = String("")
        self.plan_thread = UInt64(0)
        self.marks = _Marks(_PROBE_TASKS)

    def run(mut self, port: UInt16) raises:
        self.plan_thread = _thread_self()
        var s = Session()
        try:
            _seal(s)
            _bind_s3(s)
            self.postgres = _ints(
                plan_result_with(s, _postgres_plan_bytes(port), _connectors())
            )
            self.s3 = _ints(plan_result_with(s, _s3_plan_bytes(s), _connectors()))
        except e:
            self.error = String(e)
        ref d = s.engine.runtime.dispatcher()
        var back = d.run_with_state[_Marks, _Probe](
            self.marks, _Probe(_pad=0), _PROBE_TASKS, CancellationToken.never(),
        )
        _ = back^


def _range(first: Int, n: Int) -> List[Int]:
    var out = List[Int]()
    for i in range(n):
        out.append(first + i)
    return out^


def _same(got: List[Int], want: List[Int], what: String) raises:
    assert_equal(len(got), len(want), what + ": row count")
    for i in range(len(want)):
        assert_equal(got[i], want[i], what + ": row " + String(i))


def test_a_postgres_scan_and_an_s3_read_finish_on_marked_engine_workers() raises:
    var body = _Body()
    var log = run_fake_postgres(_script(), body)
    assert_equal(body.error, "")
    _same(body.postgres, _range(1000, 3), "the Postgres scan")
    _same(body.s3, _range(0, 40) + _range(100, 9), "the S3 read")
    assert_equal(log.connections(), 2)
    assert_equal(log.user(1), String(_PG_USER))
    var probe = log.statements(0)
    assert_equal(len(probe), 1)
    assert_equal(probe[0], String(_SELECT))
    var open = log.statements(1)
    assert_equal(len(open), 5)
    assert_equal(open[0], String(_BEGIN))
    assert_equal(open[1], String(_SELECT))
    assert_equal(open[2], pg_table_pages_sql("public", "t"))
    assert_equal(open[3], _copy_sql())
    assert_equal(open[4], String(_COMMIT))
    for t in range(_PROBE_TASKS):
        var task = "probe task " + String(t)
        assert_true(body.marks.marked[t], task + ": its worker is marked")
        assert_true(body.marks.thread[t] != UInt64(0), task + " ran")
        assert_true(
            body.marks.thread[t] != body.plan_thread,
            task + " ran on a worker, not the thread that ran the plans",
        )


def main() raises:
    var suite = TestSuite()
    suite.test[test_a_postgres_scan_and_an_s3_read_finish_on_marked_engine_workers]()
    suite^.run()
