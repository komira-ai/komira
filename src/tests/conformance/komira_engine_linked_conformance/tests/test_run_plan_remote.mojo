# =============================================================================
# libkomira runs a plan over Parquet objects in S3 and Azure, served on loopback
# =============================================================================
#
# Covers: plans bound from SQL in this process against a catalog this file
# owns, encoded (plan_wire) and run by the published libkomira
# (`komira_plan_stream`) on a session of two workers (`SoSession`), whose
# remote tables are read from the S3 fake (komira_test_fake_s3) and the Azure
# Blob fake (komira_test_fake_azure), each served on a loopback port
# (`LoopbackStore`): a filter, a projection and a GROUP BY, a table of two
# keys, and one key in two buckets (two containers) under UNION ALL answer the
# rows the same files answer as local tables on the same session; a missing
# and a refused object are the store's NOT_FOUND and PERMISSION_DENIED at step
# execute, naming the object's URL.
#
# The file loads the built libkomira and links no engine. How a plan reaches
# a store: each remote table of the catalog is a ParquetSource of its own keys
# that names a session binding (`bound_source`), so the plan carries the keys
# and the name and no store. The session binds that name to an object of the
# bucket (komira_bind_source, with an endpoint, a region and a sealed
# credential), and libkomira reads the plan's keys from the bucket of the
# binding with its own connector, as sdk_exec's run_plan_with reads them
# through the opener it is given. Each test writes the Parquet files under
# `test_tmpdir()` and seeds the same bytes in the fakes. Each test stops its
# stores at the end, which raises when a connection to either failed.
#
# The GCS cases of the same plans stay in sdk_exec's test_run_plan_remote:
# libkomira reads GCS over gRPC on TLS only (src/so/gcs_access.mojo), so no
# fake on loopback serves it.
#
# What each test proves:
#   * test_s3_filter_projection_and_group_by_answer_the_rows_written: over an S3
#     object of 40 rows in row groups of 7, a filter with a projection and
#     ORDER BY gives ids 10 .. 30 with their strings, equal to the local plan's
#     rows; GROUP BY a string with count, min and max gives 14/13/13, 0/1/2 and
#     39/37/38, and an ungrouped count gives 40.
#   * test_azure_filter_projection_and_group_by_answer_the_rows_written: the
#     same answers over the Azure blob.
#   * test_a_table_of_two_keys_reads_both_in_every_store: a source listing two
#     keys answers the 49 rows of both files in S3 and Azure, as the local
#     directory of the two files does.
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
# =============================================================================

from std.os import makedirs
from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatch, RecordBatchBuilder, SchemaBuilder
from arrow.string_array import StringArray
from arrow.table import Table
from komira_so_door import REFUSED_AT_EXECUTE, SoRefusal
from komira_so_session import KOMIRA_BIND_SESSION, SoSession
from komira_so_stores import LoopbackStore
from komira_test_fake_azure import FakeAzureConnector
from komira_test_fake_s3 import FakeS3Connector
from parquet_footers.parquet_footers import ParquetFooters
from parquet_writer.record_batch_writer import (
    write_record_batch_to_parquet_bytes,
)
from plan_expr.fs_descriptor_pod import (
    FS_SCHEME_AZURE,
    FS_SCHEME_S3,
    FsDescriptorPod,
)
from plan_proto.bound_source import (
    AddressingStyleWire,
    WireBoundSource,
    WireFileSource,
    WireSourceAccess,
)
from plan_wire import plan_to_bytes
from proto_codec import encode_proto
from runtime_paths import test_tmpdir
from scan_source.parquet_source import ParquetSource
from sql.sql_catalog import SqlCatalog
from sql.sql_frontend import plan_from_sql
from sql_parquet_catalog.catalog_tables import register_parquet_table

# The kinds and fields of komira.h (src/so/abi/komira.tsv):
# KOMIRA_CRED_AWS_KEYS and _AZURE_KEY; KOMIRA_FIELD_KEY_ID, _SECRET, _ACCOUNT
# and _KEY.
comptime KOMIRA_CRED_AWS_KEYS: Int32 = 1
comptime KOMIRA_CRED_AZURE_KEY: Int32 = 5
comptime KOMIRA_FIELD_KEY_ID: Int32 = 1
comptime KOMIRA_FIELD_SECRET: Int32 = 2
comptime KOMIRA_FIELD_ACCOUNT: Int32 = 7
comptime KOMIRA_FIELD_KEY: Int32 = 8

comptime _KEY_ID = "AKIDEXAMPLE"
comptime _SECRET = "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"
comptime _ACCOUNT = "devstoreaccount1"
comptime _AZURE_KEY = "VGhpcyBpcyBhIGZha2Uga2V5IGZvciB0ZXN0aW5nIDEyMzQ1Njc4OTAxMjMK"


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


# ---- the stores: S3 buckets `lake` and `other`, Azure containers `box` and
# `other`; in each, t/a.parquet and t/b.parquet in the first, and t/a.parquet
# holding file b's rows in `other` ------------------------------------------


def _mk_s3(trap: String = "") raises -> FakeS3Connector:
    """Bucket `lake`: t/a.parquet and t/b.parquet; bucket `other`:
    t/a.parquet holding file b's rows. With `trap`, every request for that key
    is answered 403."""
    var c = FakeS3Connector(trap=trap)
    c.seed_bytes("t/a.parquet", _bytes_a())
    c.seed_bytes("t/b.parquet", _bytes_b())
    c.seed_in("other", "t/a.parquet", _bytes_b())
    return c^


def _mk_azure(trap: String = "") raises -> FakeAzureConnector:
    """Container `box`: t/a.parquet and t/b.parquet; container `other`:
    t/a.parquet holding file b's rows. With `trap`, every request for that
    blob is answered 403."""
    var c = FakeAzureConnector(trap=trap)
    c.seed("box", "t/a.parquet", _bytes_a())
    c.seed("box", "t/b.parquet", _bytes_b())
    c.seed("other", "t/a.parquet", _bytes_b())
    return c^


def _source(location: String, credential: String, endpoint: String, region: String) raises -> List[UInt8]:
    """The bytes of a WireBoundSource naming the object `location`."""
    var access = WireSourceAccess(credential, endpoint, region, AddressingStyleWire(0), String(""))
    var files = WireFileSource(location, Optional[WireSourceAccess](access^), False)
    return encode_proto(WireBoundSource(1, Optional[WireFileSource](files^)))


struct _Stores(Movable):
    """The two fakes, each on its own loopback endpoint, and a session of two
    workers that binds the names the remote tables read through: `lake` and
    `s3_other` (S3 buckets `lake` and `other`), `box` and `az_other` (Azure
    containers `box` and `other`). Each name is bound to an object of its
    bucket the store serves (t/b.parquet in `lake` and `box`, so a trap on
    t/a.parquet does not refuse the binding, whose footer is read when it is
    bound); a plan reads its own keys from the bucket. With `trap`, whose
    403 is answered in every bucket, only `lake` and `box` are bound."""

    var s3: LoopbackStore[FakeS3Connector]
    var azure: LoopbackStore[FakeAzureConnector]
    var session: SoSession

    def __init__(out self, trap: String = "") raises:
        self.s3 = LoopbackStore[FakeS3Connector](_mk_s3(trap))
        self.azure = LoopbackStore[FakeAzureConnector](_mk_azure(trap))
        self.session = SoSession.open(workers=2)
        var aws = self.session.credential_add(KOMIRA_CRED_AWS_KEYS, "s3")
        self.session.credential_set(aws, KOMIRA_FIELD_KEY_ID, String(_KEY_ID))
        self.session.credential_set(aws, KOMIRA_FIELD_SECRET, String(_SECRET))
        self.session.credential_seal(aws, KOMIRA_BIND_SESSION)
        var az = self.session.credential_add(KOMIRA_CRED_AZURE_KEY, "az")
        self.session.credential_set(az, KOMIRA_FIELD_ACCOUNT, String(_ACCOUNT))
        self.session.credential_set(az, KOMIRA_FIELD_KEY, String(_AZURE_KEY))
        self.session.credential_seal(az, KOMIRA_BIND_SESSION)
        var s3_at = self.s3.endpoint()
        var az_at = self.azure.endpoint()
        self.session.bind_source("lake", _source("s3://lake/t/b.parquet", "s3", s3_at, "us-east-1"))
        self.session.bind_source("box", _source("az://box/t/b.parquet", "az", az_at, ""))
        if trap.byte_length() == 0:
            self.session.bind_source("s3_other", _source("s3://other/t/a.parquet", "s3", s3_at, "us-east-1"))
            self.session.bind_source("az_other", _source("az://other/t/a.parquet", "az", az_at, ""))

    def stop(deinit self) raises:
        """Stop both fakes; raises when a connection to either failed."""
        _ = self.s3^.stop()
        _ = self.azure^.stop()


# ---- the catalog the plans are bound against -------------------------------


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
    scheme: UInt8,
    bucket: String,
    binding: String,
) raises:
    """Table `name`: `keys` of `bucket` of the store `scheme`, with the file
    schema of the local table `schema_of`, read through the session binding
    `binding`."""
    var schema = ctx.catalog.table_of(schema_of).source._parquet.value().schema()
    var ps = ParquetSource.partitioned(
        keys^, schema^, List[Field](), List[List[String]]()
    ).with_fs_descriptor(FsDescriptorPod.cloud(scheme, bucket, 0))
    ps.bound_source = binding
    ctx.catalog.add_parquet_source(name, ps^)


def _keys(a: String, b: String = "") -> List[String]:
    var out = List[String]()
    out.append(a)
    if b.byte_length() > 0:
        out.append(b)
    return out^


def _authoring(name: String) raises -> _Authoring:
    """Local tables local_a, local_b and local_ab (a directory of both
    files); remote tables s3_a (s3://lake/t/a.parquet) and az_a
    (az://box/t/a.parquet)."""
    var ctx = _Authoring()
    var dir = test_tmpdir() + "/linked_run_plan_remote_" + name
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
    _add_remote(ctx, "s3_a", _keys("t/a.parquet"), "local_a", FS_SCHEME_S3, "lake", "lake")
    _add_remote(ctx, "az_a", _keys("t/a.parquet"), "local_a", FS_SCHEME_AZURE, "box", "box")
    return ctx^


def _plan(ctx: _Authoring, sql: String) raises -> List[UInt8]:
    return plan_to_bytes(plan_from_sql(sql, ctx.catalog, ctx.footers))


def _run(mut stores: _Stores, ctx: _Authoring, sql: String) raises -> Table:
    return stores.session.door.run(_plan(ctx, sql))


# ---- reading answers -------------------------------------------------------


def _ints(result: Table, col: Int) raises -> List[Int]:
    var r = List[Int]()
    for b in range(result.num_chunks()):
        ref batch = result.chunk(b)
        var a = batch.column_at(col).as_primitive[DType.int64]()
        for i in range(batch.num_rows()):
            r.append(Int(a.get(i)))
    return r^


def _strs(result: Table, col: Int) raises -> List[String]:
    var r = List[String]()
    for b in range(result.num_chunks()):
        ref batch = result.chunk(b)
        var a = batch.column_at(col).as_string()
        for i in range(batch.num_rows()):
            r.append(a.get(i))
    return r^


def _sorted(var v: List[Int]) -> List[Int]:
    for i in range(1, len(v)):
        var j = i
        while j > 0 and v[j - 1] > v[j]:
            v.swap_elements(j - 1, j)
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


# ---- the tests -------------------------------------------------------------


def _check_filter(local: Table, remote: Table, what: String) raises:
    _same_ints(_ints(remote, 1), _ints(local, 1), what + " id")
    _same_strs(_strs(remote, 0), _strs(local, 0), what + " s")
    # The rows the test wrote: id 10 .. 30.
    var ids = _ints(remote, 1)
    assert_equal(len(ids), 21, what)
    assert_equal(ids[0], 10, what)
    assert_equal(ids[20], 30, what)
    assert_equal(_strs(remote, 0)[0], _s_of(10), what)


def _check_group(local: Table, remote: Table, what: String) raises:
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


def _answers_the_rows_written(table: String, what: String) raises:
    """The filter, the GROUP BY and the count of the remote table `table`,
    each held to the local table's answer on the same session."""
    var ctx = _authoring(what + "_answers")
    var stores = _Stores()
    var local = _run(stores, ctx, "SELECT s, id FROM local_a" + String(_FILTER))
    _check_filter(local, _run(stores, ctx, "SELECT s, id FROM " + table + String(_FILTER)), what)
    var lg = _run(stores, ctx, String(_AGG) + "local_a" + String(_GROUP))
    _check_group(lg, _run(stores, ctx, String(_AGG) + table + String(_GROUP)), what)
    _same_ints(_ints(_run(stores, ctx, "SELECT count(*) FROM " + table), 0), [40], what + " count(*)")
    stores^.stop()


def test_s3_filter_projection_and_group_by_answer_the_rows_written() raises:
    _answers_the_rows_written("s3_a", "s3")


def test_azure_filter_projection_and_group_by_answer_the_rows_written() raises:
    _answers_the_rows_written("az_a", "azure")


def test_a_table_of_two_keys_reads_both_in_every_store() raises:
    var ctx = _authoring("keys")
    _add_remote(ctx, "s3_ab", _keys("t/a.parquet", "t/b.parquet"), "local_a", FS_SCHEME_S3, "lake", "lake")
    _add_remote(ctx, "az_ab", _keys("t/a.parquet", "t/b.parquet"), "local_a", FS_SCHEME_AZURE, "box", "box")
    var stores = _Stores()
    var want = _ints(_run(stores, ctx, "SELECT id FROM local_ab ORDER BY id"), 0)
    assert_equal(len(want), 49)
    _same_ints(_ints(_run(stores, ctx, "SELECT id FROM s3_ab ORDER BY id"), 0), want, "s3 id")
    _same_ints(_ints(_run(stores, ctx, "SELECT id FROM az_ab ORDER BY id"), 0), want, "azure id")
    stores^.stop()


def test_one_key_in_two_buckets_is_two_objects_in_every_store() raises:
    var ctx = _authoring("buckets")
    _add_remote(ctx, "s3_other_a", _keys("t/a.parquet"), "local_b", FS_SCHEME_S3, "other", "s3_other")
    _add_remote(ctx, "az_other_a", _keys("t/a.parquet"), "local_b", FS_SCHEME_AZURE, "other", "az_other")
    var stores = _Stores()
    var want = _sorted(_ints(_run(stores, ctx, "SELECT id FROM local_a UNION ALL SELECT id FROM local_b"), 0))
    assert_equal(len(want), 49)
    assert_equal(want[48], 108)
    var s3 = _run(stores, ctx, "SELECT id FROM s3_a UNION ALL SELECT id FROM s3_other_a")
    _same_ints(_sorted(_ints(s3, 0)), want, "s3 id")
    var azure = _run(stores, ctx, "SELECT id FROM az_a UNION ALL SELECT id FROM az_other_a")
    _same_ints(_sorted(_ints(azure, 0)), want, "azure id")
    stores^.stop()


def _expect_refused(var r: SoRefusal, kind: String, url: String) raises:
    assert_equal(r.step, REFUSED_AT_EXECUTE, String(r))
    assert_true(String("StoreError[") + kind + "]" in r.message, r.message)
    assert_true(url in r.message, r.message)


def test_a_missing_object_is_refused_at_execute_naming_it() raises:
    var ctx = _authoring("missing")
    _add_remote(ctx, "s3_missing", _keys("t/missing.parquet"), "local_a", FS_SCHEME_S3, "lake", "lake")
    _add_remote(ctx, "az_missing", _keys("t/missing.parquet"), "local_a", FS_SCHEME_AZURE, "box", "box")
    var stores = _Stores()
    _expect_refused(
        stores.session.door.refusal(_plan(ctx, "SELECT id FROM s3_missing")),
        "NOT_FOUND",
        "s3://lake/t/missing.parquet",
    )
    _expect_refused(
        stores.session.door.refusal(_plan(ctx, "SELECT id FROM az_missing")),
        "NOT_FOUND",
        "az://box/t/missing.parquet",
    )
    stores^.stop()


def test_a_refused_object_is_refused_at_execute_naming_it() raises:
    var ctx = _authoring("denied")
    var stores = _Stores(trap="t/a.parquet")
    _expect_refused(
        stores.session.door.refusal(_plan(ctx, "SELECT id FROM s3_a")),
        "PERMISSION_DENIED",
        "s3://lake/t/a.parquet",
    )
    _expect_refused(
        stores.session.door.refusal(_plan(ctx, "SELECT id FROM az_a")),
        "PERMISSION_DENIED",
        "az://box/t/a.parquet",
    )
    stores^.stop()


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
