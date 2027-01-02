# =============================================================================
# run_plan_with over Parquet objects in GCS: a plan, no SQL door
# =============================================================================
#
# Covers: run_plan_with (engine_plan) of a plan bound from SQL against a
# catalog this file owns, whose tables have a ParquetSource naming a GCS
# bucket, run on a fresh context with no table registered through GcsScanFs
# over the in-memory fake GCS backend: a filter, a projection and a GROUP BY,
# a table of two keys, and one key in two buckets under UNION ALL answer the
# rows the same files answer locally through run_plan; a missing and a refused
# object are the store's NOT_FOUND and PERMISSION_DENIED at step execute;
# run_plan (LocalOnlyScanFs) refuses an S3, a GCS and an Azure scan, and the
# GCS opener an S3 and an Azure scan, with SCAN_FS_UNSERVED at step execute.
#
# The same plans over S3 and Azure run through the published libkomira, over
# the fakes served on loopback: komira_engine_linked_conformance's
# test_run_plan_remote, which compiles none of the engine. GCS stays here:
# libkomira reads GCS over gRPC on TLS only (src/so/gcs_access.mojo), so no
# fake on loopback serves it, and its fake is a backend handed to the opener
# in this process.
#
# Each opener refuses a scan of the two other stores, and one test holds each
# pair:
#   - the S3 opener, a gs:// and an az:// scan: test_another_scheme_is_refused
#     in objectstore_s3's test_s3_scan_fs;
#   - the Azure opener, a gs:// and an s3:// scan:
#     test_another_scheme_is_refused in azure_blob's test_azure_scan_fs;
#   - the GCS opener, an s3:// and an az:// scan, refused at the run's step
#     execute: test_the_gcs_opener_refuses_a_scan_of_another_store here.
#
# Each test writes Parquet files under `test_tmpdir()` and seeds the same bytes
# in the fake (objects in memory, no socket). The plan is bound by
# `plan_from_sql` (which is not the SQL door) against the file's own catalog,
# which holds the local tables and the remote ones; it runs by `run_plan_with` on a
# fresh context. Two workers, so the scan's per-worker file systems each build
# their own store.
#
# What each test proves:
#   * test_gcs_filter_projection_and_group_by_answer_the_rows_written: over a
#     GCS object of 40 rows in row groups of 7, a filter with a projection and
#     ORDER BY gives ids 10 .. 30 with their strings, equal to the local plan's
#     rows; GROUP BY a string with count, min and max gives 14/13/13, 0/1/2 and
#     39/37/38, and an ungrouped count gives 40.
#   * test_a_gcs_table_of_two_keys_reads_both: a source listing two keys
#     answers the 49 rows of both files, as the local directory of the two
#     files does.
#   * test_one_gcs_key_in_two_buckets_is_two_objects: a UNION ALL of the key
#     `t/a.parquet` of two buckets holding different rows answers both
#     objects' rows (49, the largest id 108): the optimizer's shared-subtree
#     rewrite does not merge the two scans. Catches a rewrite that reads one
#     object for both.
#   * test_a_missing_gcs_object_is_refused_at_execute_naming_it: a key the
#     bucket lacks is GCS's NOT_FOUND error naming the object's URL, at step
#     execute.
#   * test_a_refused_gcs_object_is_refused_at_execute_naming_it: an object GCS
#     denies is its PERMISSION_DENIED error naming the object's URL, at step
#     execute.
#   * test_run_plan_refuses_a_remote_scan_without_an_opener: run_plan reads the
#     local file system only, so each remote table is refused at step execute
#     with SCAN_FS_UNSERVED naming the store, word for word, and a local plan
#     still answers 40 on the same context.
#   * test_the_gcs_opener_refuses_a_scan_of_another_store: an S3 and an Azure
#     table run with the GCS opener are refused at step execute with
#     SCAN_FS_UNSERVED naming the store the opener does not serve.
# =============================================================================

from std.os import makedirs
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
from objectstore_gcs import (
    FakeGcsStorageBackend,
    GcsScanFs,
    GcsStorageBackend,
    ListPageRaw,
    ObjectMetaRaw,
)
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


# ---- the data: two files, the same bytes on disk and in the fake ----------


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
    (gs://raw/t/a.parquet) and az_a (az://box/t/a.parquet). Only gcs_a is
    read: the S3 and Azure tables are refused before a store is reached."""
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


def _on_gcs(ctx: _Authoring, sql: String) raises -> SqlOutcome:
    var run = _fresh()
    return _ok(run_plan_with(run, _plan(ctx, sql), _gcs()), sql)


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


def test_gcs_filter_projection_and_group_by_answer_the_rows_written() raises:
    var ctx = _authoring("gcs_answers")
    var local = _local(ctx, "SELECT s, id FROM local_a" + String(_FILTER))
    _check_filter(local, _on_gcs(ctx, "SELECT s, id FROM gcs_a" + String(_FILTER)), "gcs")
    var lg = _local(ctx, String(_AGG) + "local_a" + String(_GROUP))
    _check_group(lg, _on_gcs(ctx, String(_AGG) + "gcs_a" + String(_GROUP)), "gcs")
    _same_ints(_ints(_on_gcs(ctx, "SELECT count(*) FROM gcs_a"), 0), [40], "gcs count(*)")


def test_a_gcs_table_of_two_keys_reads_both() raises:
    var ctx = _authoring("keys")
    _add_remote(ctx, "gcs_ab", _keys("t/a.parquet", "t/b.parquet"), "local_a", "gs://raw/t")
    var want = _ints(_local(ctx, "SELECT id FROM local_ab ORDER BY id"), 0)
    assert_equal(len(want), 49)
    _same_ints(_ints(_on_gcs(ctx, "SELECT id FROM gcs_ab ORDER BY id"), 0), want, "gcs id")


def test_one_gcs_key_in_two_buckets_is_two_objects() raises:
    var ctx = _authoring("buckets")
    _add_remote(ctx, "gcs_other_a", _keys("t/a.parquet"), "local_b", "gs://other/t/a.parquet")
    var want = _sorted(_ints(_local(ctx, "SELECT id FROM local_a UNION ALL SELECT id FROM local_b"), 0))
    assert_equal(len(want), 49)
    assert_equal(want[48], 108)
    var gcs = _on_gcs(ctx, "SELECT id FROM gcs_a UNION ALL SELECT id FROM gcs_other_a")
    _same_ints(_sorted(_ints(gcs, 0)), want, "gcs id")


def _expect_refused(
    var out: SqlOutcome, kind: String, url: String
) raises:
    var r = _refusal(out^)
    assert_equal(r.step, String(STEP_EXECUTE))
    assert_true(String("StoreError[") + kind + "]" in r.reason, r.reason)
    assert_true(url in r.reason, r.reason)


def test_a_missing_gcs_object_is_refused_at_execute_naming_it() raises:
    var ctx = _authoring("missing")
    _add_remote(ctx, "gcs_missing", _keys("t/missing.parquet"), "local_a", "gs://raw/t")
    var run = _fresh()
    _expect_refused(
        run_plan_with(run, _plan(ctx, "SELECT id FROM gcs_missing"), _gcs()),
        "NOT_FOUND",
        "gs://raw/t/missing.parquet",
    )


def test_a_refused_gcs_object_is_refused_at_execute_naming_it() raises:
    var ctx = _authoring("denied")
    _add_remote(ctx, "gcs_denied", _keys(_DENIED), "local_a", "gs://raw/t")
    var run = _fresh()
    _expect_refused(
        run_plan_with(run, _plan(ctx, "SELECT id FROM gcs_denied"), _gcs()),
        "PERMISSION_DENIED",
        "gs://raw/t/denied.parquet",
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


def test_the_gcs_opener_refuses_a_scan_of_another_store() raises:
    var ctx = _authoring("crossed")
    var run = _fresh()
    _expect_unserved(
        run_plan_with(run, _plan(ctx, "SELECT id FROM s3_a"), _gcs()), "s3://lake"
    )
    _expect_unserved(
        run_plan_with(run, _plan(ctx, "SELECT id FROM az_a"), _gcs()), "az://box"
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
