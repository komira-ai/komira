# =============================================================================
# run_plan_with over Parquet objects in S3, GCS and Azure: a plan, no SQL door
# =============================================================================
#
# Covers: run_plan_with (engine_plan) of a plan bound from SQL against a
# catalog this file owns, whose tables have a ParquetSource naming an S3 bucket, a GCS
# bucket or an Azure container, run on a fresh context with no table registered
# through S3ScanFs over the fake S3, GcsScanFs over the in-memory fake GCS
# backend and AzureScanFs over the fake Blob service: a filter, a projection and
# a GROUP BY, a table of two keys, and one key in two buckets (two containers)
# under UNION ALL answer the rows the same files answer locally through
# run_plan; a missing and a refused object are the store's NOT_FOUND and
# PERMISSION_DENIED at step execute; run_plan (LocalOnlyScanFs) and an opener of
# another store refuse the scan with SCAN_FS_UNSERVED at step execute.
#
# Each test writes Parquet files under `test_tmpdir()` and seeds the same bytes
# in the fakes (objects in memory, no socket). The plan is bound by
# `plan_from_sql` (which is not the SQL door) against the file's own catalog,
# which holds the local tables and the remote ones; it runs by `run_plan_with` on a
# fresh context. Two workers, so the scan's per-worker file systems each build
# their own store.
#
# What each test proves:
#   * test_s3_filter_projection_and_group_by_answer_the_rows_written: over an S3
#     object of 40 rows in row groups of 7, a filter with a projection and
#     ORDER BY gives ids 10 .. 30 with their strings, equal to the local plan's
#     rows; GROUP BY a string with count, min and max gives 14/13/13, 0/1/2 and
#     39/37/38, and an ungrouped count gives 40.
#   * test_gcs_filter_projection_and_group_by_answer_the_rows_written: the same
#     answers over the GCS object.
#   * test_azure_filter_projection_and_group_by_answer_the_rows_written: the
#     same answers over the Azure blob.
#   * test_a_table_of_two_keys_reads_both_in_every_store: a source listing two
#     keys answers the 49 rows of both files in S3, GCS and Azure, as the
#     local directory of the two files does.
#   * test_one_key_in_two_buckets_is_two_objects_in_every_store: a UNION ALL of
#     the key `t/a.parquet` of two buckets (two containers) holding different
#     rows answers both objects' rows (49, the largest id 108) in each store:
#     the optimizer's shared-subtree rewrite does not merge the two scans.
#     Catches a rewrite that reads one object for both.
#   * test_a_missing_object_is_refused_at_execute_naming_it: in each store a
#     key the bucket lacks is the store's NOT_FOUND error naming the object's
#     URL, at step execute.
#   * test_a_refused_object_is_refused_at_execute_naming_it: in each store an
#     object the store denies is the store's PERMISSION_DENIED error naming the
#     object's URL, at step execute.
#   * test_run_plan_refuses_a_remote_scan_without_an_opener: run_plan reads the
#     local file system only, so each remote table is refused at step execute
#     with SCAN_FS_UNSERVED naming the store, word for word, and a local plan
#     still answers 40 on the same context.
#   * test_an_opener_for_another_store_refuses_the_scan: an S3, a GCS and an
#     Azure table run with an opener of each other store are refused at step
#     execute with SCAN_FS_UNSERVED naming the store the opener does not serve.
# =============================================================================

from std.os import makedirs
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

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
from arrow.string_array import StringArray
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.runtime import PerCoreAsyncRuntime
from aws_core import AwsCredential, FixedClock, StaticCredsSource
from azure_blob import AzureClientSpec, AzureConfig, AzureCredential, AzureScanFs
from azure_core import AzureSharedKey
from http_client.client import HttpClientConfig
from objectstore_gcs import (
    FakeGcsStorageBackend,
    GcsScanFs,
    GcsStorageBackend,
    ListPageRaw,
    ObjectMetaRaw,
)
from objectstore_s3 import S3Config, S3ScanFs
from parquet_footers.parquet_footers import ParquetFooters
from parquet_writer.record_batch_writer import (
    write_record_batch_to_parquet_bytes,
)
from plan_expr.fs_descriptor_pod import FsDescriptorPod
from plan_ir.logical_plan import LogicalPlan
from runtime_paths import test_tmpdir
from scan_source.parquet_source import ParquetSource
from sdk_exec.engine_context import EngineContext
from sdk_exec.engine_options import EngineOptions
from sdk_exec.engine_plan import (
    STEP_EXECUTE,
    SqlOutcome,
    SqlRefusal,
    run_plan,
    run_plan_with,
)
from source_url.source_url import source_scheme_for_url
from sql.sql_catalog import SqlCatalog
from sql.sql_frontend import plan_from_sql
from sql_parquet_catalog.catalog_tables import register_parquet_table

from komira_test_fake_azure import FakeAzureConnector
from komira_test_fake_s3 import FakeS3Connector

comptime _S3Opener = S3ScanFs[
    PerCoreAsyncRuntime[NoopSink], FakeS3Connector, StaticCredsSource, FixedClock
]


# ---- the data: two files, the same bytes on disk and in each store ---------


def _s_of(id: Int) -> String:
    return String("s") + String(id % 3)


def _batch(first: Int, n: Int) raises -> RecordBatch:
    """Rows id = first .. first + n - 1 with s = _s_of(id)."""
    var ids = PrimitiveArray[DType.int64].allocate(n)
    var strs = List[String]()
    for i in range(n):
        ids.set(i, Int64(first + i))
        strs.append(_s_of(first + i))
    var sb = SchemaBuilder()
    var rb = RecordBatchBuilder()
    sb.add_field(Field("id", ArrowType.INT64, False))
    rb.add_column(Column.from_primitive[DType.int64](ids^))
    sb.add_field(Field("s", ArrowType.STRING, False))
    rb.add_column(Column.from_string(StringArray.from_strings(strs)))
    return rb.build(sb.build())


def _bytes_a() raises -> List[UInt8]:
    """40 rows from id 0, in row groups of 7."""
    return write_record_batch_to_parquet_bytes(_batch(0, 40), max_rows_per_rg=7)


def _bytes_b() raises -> List[UInt8]:
    """9 rows from id 100, in row groups of 4."""
    return write_record_batch_to_parquet_bytes(_batch(100, 9), max_rows_per_rg=4)


def _write(dir: String, name: String, bytes: List[UInt8]) raises -> String:
    makedirs(dir, exist_ok=True)
    var path = dir + "/" + name
    var fh = open(path, "w")
    fh.write_bytes(Span(bytes))
    fh^.close()
    return path^


# ---- GCS: bucket `raw` (t/a.parquet, t/b.parquet, t/denied.parquet) and
# bucket `other` (t/a.parquet holding file b's rows) ------------------------


comptime _DENIED = "t/denied.parquet"


struct _GcsBuckets(GcsStorageBackend, Movable, Deinitable):
    """Two `FakeGcsStorageBackend`s, one per bucket (the fake models one),
    with every verb routed by its bucket; a read of `_DENIED` in `raw` is
    refused as GCS refuses a caller without access. A bucket that is neither
    is not found."""

    var _raw: FakeGcsStorageBackend
    var _other: FakeGcsStorageBackend

    def __init__(out self) raises:
        self._raw = FakeGcsStorageBackend()
        self._other = FakeGcsStorageBackend()
        _ = self._raw.conditional_create("raw", "t/a.parquet", _bytes_a())
        _ = self._raw.conditional_create("raw", "t/b.parquet", _bytes_b())
        _ = self._raw.conditional_create("raw", _DENIED, _bytes_a())
        _ = self._other.conditional_create("other", "t/a.parquet", _bytes_b())

    @staticmethod
    def _check(method: String, bucket: String, key: String) raises:
        if bucket == "raw" and key == _DENIED:
            raise Error(
                String("StoreError[PERMISSION_DENIED] ")
                + method
                + " gs://raw/"
                + key
                + " status=403 grpc_code=7 grpc_detail=caller has no access"
            )
        if bucket != "raw" and bucket != "other":
            raise Error(
                String("StoreError[NOT_FOUND] ")
                + method
                + " gs://"
                + bucket
                + "/"
                + key
                + " status=404 grpc_code=5 grpc_detail=bucket not found"
            )

    def conditional_create(
        mut self, bucket: String, key: String, data: List[UInt8]
    ) raises -> Int64:
        Self._check("WriteObject", bucket, key)
        if bucket == "raw":
            return self._raw.conditional_create(bucket, key, data)
        return self._other.conditional_create(bucket, key, data)

    def compare_and_swap(
        mut self,
        bucket: String,
        key: String,
        data: List[UInt8],
        expected_generation: Int64,
    ) raises -> Int64:
        Self._check("WriteObject", bucket, key)
        if bucket == "raw":
            return self._raw.compare_and_swap(bucket, key, data, expected_generation)
        return self._other.compare_and_swap(bucket, key, data, expected_generation)

    def read_range(
        mut self,
        bucket: String,
        key: String,
        read_offset: Int64,
        read_limit: Int64,
    ) raises -> List[UInt8]:
        Self._check("ReadObject", bucket, key)
        if bucket == "raw":
            return self._raw.read_range(bucket, key, read_offset, read_limit)
        return self._other.read_range(bucket, key, read_offset, read_limit)

    def get_object(mut self, bucket: String, key: String) raises -> ObjectMetaRaw:
        Self._check("GetObject", bucket, key)
        if bucket == "raw":
            return self._raw.get_object(bucket, key)
        return self._other.get_object(bucket, key)

    def delete_object(mut self, bucket: String, key: String) raises:
        Self._check("DeleteObject", bucket, key)
        if bucket == "raw":
            self._raw.delete_object(bucket, key)
        else:
            self._other.delete_object(bucket, key)

    def list_objects(
        mut self,
        bucket: String,
        prefix: String,
        page_token: String,
        delimiter: String = String(""),
    ) raises -> ListPageRaw:
        Self._check("ListObjects", bucket, prefix)
        if bucket == "raw":
            return self._raw.list_objects(bucket, prefix, page_token, delimiter)
        return self._other.list_objects(bucket, prefix, page_token, delimiter)


def _mk_gcs() raises -> _GcsBuckets:
    """Each backend a file system builds holds the buckets alike."""
    return _GcsBuckets()


def _gcs() -> GcsScanFs[_GcsBuckets]:
    return GcsScanFs[_GcsBuckets](_mk_gcs)


# ---- Azure: container `box` (t/a.parquet, t/b.parquet) and container
# `other` (t/a.parquet holding file b's rows), in account devstoreaccount1 --


comptime _ACCOUNT = "devstoreaccount1"
comptime _FAKE_KEY = "VGhpcyBpcyBhIGZha2Uga2V5IGZvciB0ZXN0aW5nIDEyMzQ1Njc4OTAxMjMK"


def _seeded(var c: FakeAzureConnector) raises -> FakeAzureConnector:
    c.seed("box", "t/a.parquet", _bytes_a())
    c.seed("box", "t/b.parquet", _bytes_b())
    c.seed("other", "t/a.parquet", _bytes_b())
    return c^


def _mk_azure() raises -> FakeAzureConnector:
    """Each connector a client builds holds the containers alike."""
    return _seeded(FakeAzureConnector())


def _mk_azure_refusing_a() raises -> FakeAzureConnector:
    """As `_mk_azure`, and every request for t/a.parquet is answered 403."""
    return _seeded(FakeAzureConnector(trap="t/a.parquet"))


comptime RT = PerCoreAsyncRuntime[NoopSink]


def _reactor() raises -> Reactor[NoopSink]:
    comptime if CompilationTarget.is_linux():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)


def _azure(
    mk: def () raises thin -> FakeAzureConnector,
) raises -> AzureScanFs[RT, FakeAzureConnector]:
    return AzureScanFs[RT, FakeAzureConnector](
        AzureClientSpec[RT, FakeAzureConnector](
            AzureConfig.azurite(String(_ACCOUNT)),
            AzureCredential.shared_key(AzureSharedKey(String(_ACCOUNT), String(_FAKE_KEY))),
            mk,
            _reactor,
        )
    )



# ---- S3: bucket `lake` (t/a.parquet, t/b.parquet) and bucket `other` ----------




def _mk_s3() raises -> FakeS3Connector:
    """Bucket `lake`: t/a.parquet and t/b.parquet; bucket `other`:
    t/a.parquet holding file b's rows. Each store a file system builds gets
    a connector seeded alike."""
    var c = FakeS3Connector()
    c.seed_bytes("t/a.parquet", _bytes_a())
    c.seed_bytes("t/b.parquet", _bytes_b())
    c.seed_in("other", "t/a.parquet", _bytes_b())
    return c^


def _mk_s3_refusing_a() raises -> FakeS3Connector:
    """As `_mk_s3`, and every request for t/a.parquet is answered 403."""
    var c = FakeS3Connector(trap="t/a.parquet")
    c.seed_bytes("t/a.parquet", _bytes_a())
    return c^



def _s3(mk: def () raises thin -> FakeS3Connector) raises -> _S3Opener:
    return _S3Opener(
        S3Config.custom_endpoint("us-east-1", "http://127.0.0.1:9000"),
        mk,
        _reactor,
        HttpClientConfig.defaults(),
        StaticCredsSource(
            AwsCredential(
                String("AKIDEXAMPLE"),
                String("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"),
                String(""),
            )
        ),
        FixedClock(1790000000),
    )


# ---- the contexts ----------------------------------------------------------


def _store(url: String) raises -> FsDescriptorPod:
    """The store of `<scheme>://<bucket>/...`: its scheme code as source_url
    maps the URL's prefix, and its bucket (container)."""
    var scheme = source_scheme_for_url(url)
    var start = url.find("://").or_else(-1) + 3
    var end = url.find("/", start).or_else(-1)
    return FsDescriptorPod.cloud(scheme, String(url[byte=start:end]), 0)


struct _Authoring(Movable):
    """The catalog and footer reader the plans of a test are bound against."""

    var catalog: SqlCatalog
    var footers: ParquetFooters

    def __init__(out self):
        self.catalog = SqlCatalog()
        self.footers = ParquetFooters()


def _add_remote(
    mut ctx: _Authoring,
    name: String,
    var keys: List[String],
    schema_of: String,
    url: String,
) raises:
    """Table `name`: `keys` of the store `url` names, with the file schema of
    the local table `schema_of`."""
    var schema = ctx.catalog.table_of(schema_of).source._parquet.value().schema()
    var ps = ParquetSource.partitioned(
        keys^, schema^, List[Field](), List[List[String]]()
    ).with_fs_descriptor(_store(url))
    ctx.catalog.add_parquet_source(name, ps^)


def _keys(a: String, b: String = "") -> List[String]:
    var out = List[String]()
    out.append(a)
    if b.byte_length() > 0:
        out.append(b)
    return out^


def _authoring(name: String) raises -> _Authoring:
    """Local tables local_a, local_b and local_ab (a directory of both
    files); remote tables s3_a (s3://lake/t/a.parquet), gcs_a
    (gs://raw/t/a.parquet) and az_a (az://box/t/a.parquet)."""
    var ctx = _Authoring()
    var dir = test_tmpdir() + "/run_plan_remote_" + name
    register_parquet_table(
        ctx.catalog,
        "local_a",
        _write(dir + "/a", "a.parquet", _bytes_a()),
        ctx.footers,
    )
    register_parquet_table(
        ctx.catalog,
        "local_b",
        _write(dir + "/b", "b.parquet", _bytes_b()),
        ctx.footers,
    )
    _ = _write(dir + "/ab", "a.parquet", _bytes_a())
    _ = _write(dir + "/ab", "b.parquet", _bytes_b())
    register_parquet_table(ctx.catalog, "local_ab", dir + "/ab", ctx.footers)
    _add_remote(ctx, "s3_a", _keys("t/a.parquet"), "local_a", "s3://lake/t/a.parquet")
    _add_remote(ctx, "gcs_a", _keys("t/a.parquet"), "local_a", "gs://raw/t/a.parquet")
    _add_remote(ctx, "az_a", _keys("t/a.parquet"), "local_a", "az://box/t/a.parquet")
    return ctx^


def _plan(ctx: _Authoring, sql: String) raises -> LogicalPlan:
    return plan_from_sql(sql, ctx.catalog, ctx.footers)


def _fresh() raises -> EngineContext:
    return EngineContext(EngineOptions(worker_count=2))


# ---- running and reading answers -------------------------------------------


def _ok(var out: SqlOutcome, sql: String) raises -> SqlOutcome:
    if out.refusal:
        assert_true(
            False,
            "refused at " + out.refusal.value().step + ": " + out.refusal.value().reason + " -- " + sql,
        )
    return out^


def _local(ctx: _Authoring, sql: String) raises -> SqlOutcome:
    var run = _fresh()
    return _ok(run_plan(run, _plan(ctx, sql)), sql)


def _on_s3(ctx: _Authoring, sql: String) raises -> SqlOutcome:
    var run = _fresh()
    return _ok(run_plan_with(run, _plan(ctx, sql), _s3(_mk_s3)), sql)


def _on_gcs(ctx: _Authoring, sql: String) raises -> SqlOutcome:
    var run = _fresh()
    return _ok(run_plan_with(run, _plan(ctx, sql), _gcs()), sql)


def _on_azure(ctx: _Authoring, sql: String) raises -> SqlOutcome:
    var run = _fresh()
    return _ok(run_plan_with(run, _plan(ctx, sql), _azure(_mk_azure)), sql)


def _ints(ref out: SqlOutcome, col: Int) raises -> List[Int]:
    var r = List[Int]()
    for b in range(len(out.batches)):
        ref batch = out.batches[b]
        var a = batch.column_at(col).as_primitive[DType.int64]()
        for i in range(batch.num_rows()):
            r.append(Int(a.get(i)))
    return r^


def _strs(ref out: SqlOutcome, col: Int) raises -> List[String]:
    var r = List[String]()
    for b in range(len(out.batches)):
        ref batch = out.batches[b]
        var a = batch.column_at(col).as_string()
        for i in range(batch.num_rows()):
            r.append(a.get(i))
    return r^


def _sorted(var v: List[Int]) -> List[Int]:
    for i in range(1, len(v)):
        var j = i
        while j > 0 and v[j - 1] > v[j]:
            var t = v[j]
            v[j] = v[j - 1]
            v[j - 1] = t
            j -= 1
    return v^


def _same_ints(got: List[Int], want: List[Int], what: String) raises:
    assert_equal(len(got), len(want), what + ": row count")
    for i in range(len(want)):
        assert_equal(got[i], want[i], what + ": row " + String(i))


def _same_strs(got: List[String], want: List[String], what: String) raises:
    assert_equal(len(got), len(want), what + ": row count")
    for i in range(len(want)):
        assert_equal(got[i], want[i], what + ": row " + String(i))


def _refusal(var out: SqlOutcome) raises -> SqlRefusal:
    assert_false(out.ok(), "expected a refusal")
    assert_equal(len(out.batches), 0)
    return out.refusal.value().copy()


# ---- the tests -------------------------------------------------------------


def _check_filter(ref local: SqlOutcome, ref remote: SqlOutcome, what: String) raises:
    _same_ints(_ints(remote, 1), _ints(local, 1), what + " id")
    _same_strs(_strs(remote, 0), _strs(local, 0), what + " s")
    # The rows the test wrote: id 10 .. 30.
    var ids = _ints(remote, 1)
    assert_equal(len(ids), 21, what)
    assert_equal(ids[0], 10, what)
    assert_equal(ids[20], 30, what)
    assert_equal(_strs(remote, 0)[0], _s_of(10), what)


def _check_group(ref local: SqlOutcome, ref remote: SqlOutcome, what: String) raises:
    _same_strs(_strs(remote, 0), _strs(local, 0), what + " group")
    for c in range(1, 4):
        _same_ints(_ints(remote, c), _ints(local, c), what + " column " + String(c))
    # The oracle: ids 0 .. 39 by id % 3 (s0: 14 rows 0..39, s1: 13 rows
    # 1..37, s2: 13 rows 2..38).
    _same_ints(_ints(remote, 1), [14, 13, 13], what + " count")
    _same_ints(_ints(remote, 2), [0, 1, 2], what + " min")
    _same_ints(_ints(remote, 3), [39, 37, 38], what + " max")


comptime _FILTER = " WHERE id >= 10 AND id < 31 ORDER BY id"
comptime _GROUP = " GROUP BY s ORDER BY s"
comptime _AGG = "SELECT s, count(*), min(id), max(id) FROM "


def test_s3_filter_projection_and_group_by_answer_the_rows_written() raises:
    var ctx = _authoring("s3_answers")
    var local = _local(ctx, "SELECT s, id FROM local_a" + String(_FILTER))
    _check_filter(local, _on_s3(ctx, "SELECT s, id FROM s3_a" + String(_FILTER)), "s3")
    var lg = _local(ctx, String(_AGG) + "local_a" + String(_GROUP))
    _check_group(lg, _on_s3(ctx, String(_AGG) + "s3_a" + String(_GROUP)), "s3")
    _same_ints(_ints(_on_s3(ctx, "SELECT count(*) FROM s3_a"), 0), [40], "s3 count(*)")


def test_gcs_filter_projection_and_group_by_answer_the_rows_written() raises:
    var ctx = _authoring("gcs_answers")
    var local = _local(ctx, "SELECT s, id FROM local_a" + String(_FILTER))
    _check_filter(local, _on_gcs(ctx, "SELECT s, id FROM gcs_a" + String(_FILTER)), "gcs")
    var lg = _local(ctx, String(_AGG) + "local_a" + String(_GROUP))
    _check_group(lg, _on_gcs(ctx, String(_AGG) + "gcs_a" + String(_GROUP)), "gcs")
    _same_ints(_ints(_on_gcs(ctx, "SELECT count(*) FROM gcs_a"), 0), [40], "gcs count(*)")


def test_azure_filter_projection_and_group_by_answer_the_rows_written() raises:
    var ctx = _authoring("azure_answers")
    var local = _local(ctx, "SELECT s, id FROM local_a" + String(_FILTER))
    _check_filter(local, _on_azure(ctx, "SELECT s, id FROM az_a" + String(_FILTER)), "azure")
    var lg = _local(ctx, String(_AGG) + "local_a" + String(_GROUP))
    _check_group(lg, _on_azure(ctx, String(_AGG) + "az_a" + String(_GROUP)), "azure")
    _same_ints(_ints(_on_azure(ctx, "SELECT count(*) FROM az_a"), 0), [40], "azure count(*)")


def test_a_table_of_two_keys_reads_both_in_every_store() raises:
    var ctx = _authoring("keys")
    _add_remote(ctx, "s3_ab", _keys("t/a.parquet", "t/b.parquet"), "local_a", "s3://lake/t")
    _add_remote(ctx, "gcs_ab", _keys("t/a.parquet", "t/b.parquet"), "local_a", "gs://raw/t")
    _add_remote(ctx, "az_ab", _keys("t/a.parquet", "t/b.parquet"), "local_a", "az://box/t")
    var want = _ints(_local(ctx, "SELECT id FROM local_ab ORDER BY id"), 0)
    assert_equal(len(want), 49)
    _same_ints(_ints(_on_s3(ctx, "SELECT id FROM s3_ab ORDER BY id"), 0), want, "s3 id")
    _same_ints(_ints(_on_gcs(ctx, "SELECT id FROM gcs_ab ORDER BY id"), 0), want, "gcs id")
    _same_ints(_ints(_on_azure(ctx, "SELECT id FROM az_ab ORDER BY id"), 0), want, "azure id")


def test_one_key_in_two_buckets_is_two_objects_in_every_store() raises:
    var ctx = _authoring("buckets")
    _add_remote(ctx, "s3_other_a", _keys("t/a.parquet"), "local_b", "s3://other/t/a.parquet")
    _add_remote(ctx, "gcs_other_a", _keys("t/a.parquet"), "local_b", "gs://other/t/a.parquet")
    _add_remote(ctx, "az_other_a", _keys("t/a.parquet"), "local_b", "az://other/t/a.parquet")
    var want = _sorted(_ints(_local(ctx, "SELECT id FROM local_a UNION ALL SELECT id FROM local_b"), 0))
    assert_equal(len(want), 49)
    assert_equal(want[48], 108)
    var s3 = _on_s3(ctx, "SELECT id FROM s3_a UNION ALL SELECT id FROM s3_other_a")
    _same_ints(_sorted(_ints(s3, 0)), want, "s3 id")
    var gcs = _on_gcs(ctx, "SELECT id FROM gcs_a UNION ALL SELECT id FROM gcs_other_a")
    _same_ints(_sorted(_ints(gcs, 0)), want, "gcs id")
    var azure = _on_azure(ctx, "SELECT id FROM az_a UNION ALL SELECT id FROM az_other_a")
    _same_ints(_sorted(_ints(azure, 0)), want, "azure id")


def _expect_refused(
    var out: SqlOutcome, kind: String, url: String
) raises:
    var r = _refusal(out^)
    assert_equal(r.step, String(STEP_EXECUTE))
    assert_true(String("StoreError[") + kind + "]" in r.reason, r.reason)
    assert_true(url in r.reason, r.reason)


def test_a_missing_object_is_refused_at_execute_naming_it() raises:
    var ctx = _authoring("missing")
    _add_remote(ctx, "s3_missing", _keys("t/missing.parquet"), "local_a", "s3://lake/t")
    _add_remote(ctx, "gcs_missing", _keys("t/missing.parquet"), "local_a", "gs://raw/t")
    _add_remote(ctx, "az_missing", _keys("t/missing.parquet"), "local_a", "az://box/t")
    var run = _fresh()
    _expect_refused(
        run_plan_with(run, _plan(ctx, "SELECT id FROM s3_missing"), _s3(_mk_s3)),
        "NOT_FOUND",
        "s3://lake/t/missing.parquet",
    )
    _expect_refused(
        run_plan_with(run, _plan(ctx, "SELECT id FROM gcs_missing"), _gcs()),
        "NOT_FOUND",
        "gs://raw/t/missing.parquet",
    )
    _expect_refused(
        run_plan_with(run, _plan(ctx, "SELECT id FROM az_missing"), _azure(_mk_azure)),
        "NOT_FOUND",
        "az://box/t/missing.parquet",
    )


def test_a_refused_object_is_refused_at_execute_naming_it() raises:
    var ctx = _authoring("denied")
    _add_remote(ctx, "gcs_denied", _keys(_DENIED), "local_a", "gs://raw/t")
    var run = _fresh()
    _expect_refused(
        run_plan_with(run, _plan(ctx, "SELECT id FROM s3_a"), _s3(_mk_s3_refusing_a)),
        "PERMISSION_DENIED",
        "s3://lake/t/a.parquet",
    )
    _expect_refused(
        run_plan_with(run, _plan(ctx, "SELECT id FROM gcs_denied"), _gcs()),
        "PERMISSION_DENIED",
        "gs://raw/t/denied.parquet",
    )
    _expect_refused(
        run_plan_with(run, _plan(ctx, "SELECT id FROM az_a"), _azure(_mk_azure_refusing_a)),
        "PERMISSION_DENIED",
        "az://box/t/a.parquet",
    )


def _expect_unserved(var out: SqlOutcome, store: String) raises:
    var r = _refusal(out^)
    assert_equal(r.step, String(STEP_EXECUTE))
    assert_equal(r.reason, "SCAN_FS_UNSERVED: no file system of this run reads " + store)


def test_run_plan_refuses_a_remote_scan_without_an_opener() raises:
    var ctx = _authoring("unserved")
    var run = _fresh()
    _expect_unserved(run_plan(run, _plan(ctx, "SELECT id FROM s3_a")), "s3://lake")
    _expect_unserved(run_plan(run, _plan(ctx, "SELECT id FROM gcs_a")), "gs://raw")
    _expect_unserved(run_plan(run, _plan(ctx, "SELECT id FROM az_a")), "az://box")
    # The local plan still answers on the same context.
    var local = _ok(run_plan(run, _plan(ctx, "SELECT count(*) FROM local_a")), "count")
    _same_ints(_ints(local, 0), [40], "local count")


def test_an_opener_for_another_store_refuses_the_scan() raises:
    var ctx = _authoring("crossed")
    var run = _fresh()
    _expect_unserved(
        run_plan_with(run, _plan(ctx, "SELECT id FROM s3_a"), _gcs()), "s3://lake"
    )
    _expect_unserved(
        run_plan_with(run, _plan(ctx, "SELECT id FROM gcs_a"), _azure(_mk_azure)),
        "gs://raw",
    )
    _expect_unserved(
        run_plan_with(run, _plan(ctx, "SELECT id FROM az_a"), _s3(_mk_s3)),
        "az://box",
    )


def main() raises:
    var suite = TestSuite()
    suite.test[test_s3_filter_projection_and_group_by_answer_the_rows_written]()
    suite.test[test_gcs_filter_projection_and_group_by_answer_the_rows_written]()
    suite.test[test_azure_filter_projection_and_group_by_answer_the_rows_written]()
    suite.test[test_a_table_of_two_keys_reads_both_in_every_store]()
    suite.test[test_one_key_in_two_buckets_is_two_objects_in_every_store]()
    suite.test[test_a_missing_object_is_refused_at_execute_naming_it]()
    suite.test[test_a_refused_object_is_refused_at_execute_naming_it]()
    suite.test[test_run_plan_refuses_a_remote_scan_without_an_opener]()
    suite.test[test_an_opener_for_another_store_refuses_the_scan]()
    suite^.run()
