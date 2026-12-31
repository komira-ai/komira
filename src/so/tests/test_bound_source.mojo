# komira_bound_source on values (`bound_source_bytes`): the WireParquetSource of a table bound on
# the session, and the plan a frontend builds from it.
#
# Tables are bound by name (`add_sql_binding_with`) on the fake S3 and Azure stores of
# test_bind_source, or from a local file; the plan is a scan of the table serialized with
# `plan_to_bytes` and run with `plan_result_with` over the same fakes.
#
# What each test proves:
#   * test_an_s3_binding_answers_its_keys_schema_and_name: the bytes of the glob bound as `trips`
#     decode to its two sorted keys, the `id` column, `bound_source` = the name asked for (in any
#     case it was asked), `fs_is_local` false.
#   * test_the_bytes_of_a_binding_hold_no_store_or_credential: the bytes hold none of the key id,
#     the secret, the credential name, the endpoint, the bucket or the Azure account and key.
#   * test_a_plan_built_from_s3_bound_source_bytes_runs_like_sql: the bytes are the scan source of
#     the plan of the table, and that plan answers the rows SQL answers.
#   * test_a_plan_built_from_azure_bound_source_bytes_runs: the same for an Azure blob.
#   * test_a_local_binding_answers_its_local_source: the bytes of a local file bound by name carry its
#     path, `fs_is_local` true and no `bound_source`, are the scan source of a plan, and that plan runs
#     on a session that bound nothing.
#   * test_an_unbound_name_is_refused_by_name: the refusal is BIND_NAME_UNBOUND, word for word, with
#     the sorted names the session binds when it binds some.
#   * test_a_table_that_is_not_parquet_is_refused_by_name: a CSV table is BIND_SOURCE_UNSUPPORTED
#     naming the table, word for word.
#   * test_binding_a_name_again_answers_the_new_source: the same name bound to another glob answers
#     the new keys.
from std.os import makedirs
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatch, RecordBatchBuilder, SchemaBuilder
from aws_core import FixedClock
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
from plan_proto.plan import WireParquetSource
from plan_wire import BIND_NAME_UNBOUND, plan_to_bytes
from proto_codec import decode_proto, encode_proto
from runtime_paths import test_tmpdir
from scan_source.source_variant import SourceVariant
from sdk_exec.arrow_result import ArrowResult
from sdk_exec.run_control import RunControl

from komira_test_fake_azure import FakeAzureConnector
from komira_test_fake_s3 import FakeS3Connector
from objectstore_gcs import FakeGcsStorageBackend
from so import (
    BIND_SOURCE_UNSUPPORTED,
    KOMIRA_BIND_SESSION,
    KOMIRA_CRED_AWS_KEYS,
    KOMIRA_CRED_AZURE_KEY,
    KOMIRA_FIELD_ACCOUNT,
    KOMIRA_FIELD_KEY,
    KOMIRA_FIELD_KEY_ID,
    KOMIRA_FIELD_SECRET,
    GcsAccess,
    Session,
    StoreConnectors,
    add_sql_binding_with,
    bound_source_bytes,
    plan_result,
    plan_result_with,
    register_csv,
    sql_result_with,
)

comptime _Connectors = StoreConnectors[
    FakeS3Connector, FakeAzureConnector, FakeGcsStorageBackend, FixedClock
]

comptime _RIGHT_KEY = "AKIDRIGHT"
comptime _SECRET = "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"
comptime _ACCOUNT = "devstoreaccount1"
comptime _AZURE_KEY = "VGhpcyBpcyBhIGZha2Uga2V5IGZvciB0ZXN0aW5nIDEyMzQ1Njc4OTAxMjMK"
comptime _S3_ENDPOINT = "http://127.0.0.1:9000"
comptime _AZURE_ENDPOINT = "http://127.0.0.1:10000"


# ---- the data ----------------------------------------------------------------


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


def _bytes_a() raises -> List[UInt8]:
    """40 rows from id 0, in row groups of 7."""
    return write_record_batch_to_parquet_bytes(_batch(0, 40), max_rows_per_rg=7)


def _bytes_b() raises -> List[UInt8]:
    """9 rows from id 100."""
    return write_record_batch_to_parquet_bytes(_batch(100, 9), max_rows_per_rg=4)


def _bytes_c() raises -> List[UInt8]:
    """3 rows from id 500."""
    return write_record_batch_to_parquet_bytes(_batch(500, 3), max_rows_per_rg=4)


def _write(dir: String, name: String, bytes: List[UInt8]) raises -> String:
    makedirs(dir, exist_ok=True)
    var path = dir + "/" + name
    var fh = open(path, "w")
    fh.write_bytes(Span(bytes))
    fh^.close()
    return path^


# ---- the stores --------------------------------------------------------------


def _mk_s3() raises -> FakeS3Connector:
    """Bucket `lake`: t/a.parquet and t/b.parquet; requests must be signed
    with AKIDRIGHT."""
    var c = FakeS3Connector(key_id=_RIGHT_KEY)
    c.seed_bytes("t/a.parquet", _bytes_a())
    c.seed_bytes("t/b.parquet", _bytes_b())
    return c^


def _mk_azure() raises -> FakeAzureConnector:
    """Container `box`: t/a.parquet."""
    var c = FakeAzureConnector()
    c.seed("box", "t/a.parquet", _bytes_a())
    return c^


def _mk_gcs(access: GcsAccess) raises -> FakeGcsStorageBackend:
    """An empty bucket: no test here reads gs://."""
    return FakeGcsStorageBackend()


def _connectors() -> _Connectors:
    return _Connectors(
        _mk_s3, _mk_s3, _mk_azure, _mk_azure, _mk_gcs, FixedClock(1790000000)
    )


# ---- the session -------------------------------------------------------------


def _seal_aws(mut s: Session, name: String, key_id: String) raises:
    var id = s.credentials.add(KOMIRA_CRED_AWS_KEYS, name)
    s.credentials.set(id, KOMIRA_FIELD_KEY_ID, key_id.as_bytes())
    s.credentials.set(id, KOMIRA_FIELD_SECRET, String(_SECRET).as_bytes())
    s.credentials.seal(id, KOMIRA_BIND_SESSION)


def _seal_azure_key(mut s: Session, name: String) raises:
    var id = s.credentials.add(KOMIRA_CRED_AZURE_KEY, name)
    s.credentials.set(id, KOMIRA_FIELD_ACCOUNT, String(_ACCOUNT).as_bytes())
    s.credentials.set(id, KOMIRA_FIELD_KEY, String(_AZURE_KEY).as_bytes())
    s.credentials.seal(id, KOMIRA_BIND_SESSION)


def _session() raises -> Session:
    """A session with AwsKeys `s3-etl` (the right key) and AzureKey
    `az-key`."""
    var s = Session()
    _seal_aws(s, "s3-etl", _RIGHT_KEY)
    _seal_azure_key(s, "az-key")
    return s^


def _source(
    location: String, credential: String, endpoint: String, region: String
) raises -> List[UInt8]:
    """The bytes of a WireBoundSource naming a WireFileSource."""
    var access = WireSourceAccess(
        credential, endpoint, region, AddressingStyleWire(0), String("")
    )
    var files = WireFileSource(
        location, Optional[WireSourceAccess](access^), False
    )
    return encode_proto(WireBoundSource(1, Optional[WireFileSource](files^)))


def _bind_s3(mut s: Session) raises:
    """`trips`: the glob s3://lake/t/*.parquet, read with `s3-etl`."""
    add_sql_binding_with(
        s,
        "trips",
        _source("s3://lake/t/*.parquet", "s3-etl", _S3_ENDPOINT, "us-east-1"),
        KOMIRA_BIND_SESSION,
        _connectors(),
    )


def _bind_azure(mut s: Session) raises:
    """`boxed`: the blob az://box/t/a.parquet, read with `az-key`."""
    add_sql_binding_with(
        s,
        "boxed",
        _source("az://box/t/a.parquet", "az-key", _AZURE_ENDPOINT, ""),
        KOMIRA_BIND_SESSION,
        _connectors(),
    )



# ---- helpers -----------------------------------------------------------------


def _ints(result: ArrowResult, column: Int) raises -> List[Int]:
    var out = List[Int]()
    for b in range(len(result.batches)):
        ref batch = result.batches[b]
        var a = batch.column_at(column).as_primitive[DType.int64]()
        for i in range(batch.num_rows()):
            out.append(Int(a.get(i)))
    return out^


def _sorted(var v: List[Int]) -> List[Int]:
    for i in range(1, len(v)):
        var j = i
        while j > 0 and v[j - 1] > v[j]:
            v.swap_elements(j - 1, j)
            j -= 1
    return v^


def _same(got: List[Int], want: List[Int], what: String) raises:
    assert_equal(len(got), len(want), what + ": row count")
    for i in range(len(want)):
        assert_equal(got[i], want[i], what + ": row " + String(i))


def _range(first: Int, n: Int) -> List[Int]:
    var out = List[Int]()
    for i in range(n):
        out.append(first + i)
    return out^


def _has(bytes: List[UInt8], text: String) -> Bool:
    """Whether the bytes of `text` occur anywhere in `bytes`."""
    var needle = List[UInt8]()
    for b in text.as_bytes():
        needle.append(b)
    return _has_bytes(bytes, needle)


def _has_bytes(bytes: List[UInt8], needle: List[UInt8]) -> Bool:
    """Whether `needle` occurs anywhere in `bytes`."""
    var n = len(needle)
    for i in range(len(bytes) - n + 1):
        var hit = True
        for j in range(n):
            if bytes[i + j] != needle[j]:
                hit = False
                break
        if hit:
            return True
    return False



def _plan_bytes(s: Session, name: String) raises -> List[UInt8]:
    """The bytes of a scan of the table `name`, as a frontend writes it from the
    bytes `bound_source_bytes` answers: the catalog's source with the name set when
    the table is bound to a store."""
    var table = s.engine.catalog.table_of(name)
    var source = table.source._parquet.value().copy()
    if not source.fs_descriptor.is_local():
        source.bound_source = name
    return plan_to_bytes(
        LogicalPlan.scan_from_source(SourceVariant(source^), table.schema.copy())
    )


def _refusal(s: Session, name: String) -> String:
    try:
        _ = bound_source_bytes(s, name)
    except e:
        return String(e)
    return String("<answered>")


def _decoded(s: Session, name: String) raises -> WireParquetSource:
    return decode_proto[WireParquetSource](bound_source_bytes(s, name))


# ---- the bytes ---------------------------------------------------------------


def test_an_s3_binding_answers_its_keys_schema_and_name() raises:
    var s = _session()
    _bind_s3(s)
    var wire = _decoded(s, "trips")
    assert_equal(len(wire.paths), 2)
    assert_equal(wire.paths[0], "t/a.parquet")
    assert_equal(wire.paths[1], "t/b.parquet")
    assert_equal(len(wire.schema.value().fields), 1)
    assert_equal(wire.schema.value().fields[0].name, "id")
    assert_true(wire.bound_source.value() == "trips")
    assert_false(wire.fs_is_local)
    var upper = _decoded(s, "TRIPS")
    assert_equal(upper.paths[1], "t/b.parquet")
    assert_true(upper.bound_source.value() == "TRIPS")


def test_the_bytes_of_a_binding_hold_no_store_or_credential() raises:
    var s = _session()
    _bind_s3(s)
    _bind_azure(s)
    var held: List[String] = [
        String(_RIGHT_KEY),
        String(_SECRET),
        String(_ACCOUNT),
        String(_AZURE_KEY),
        String("s3-etl"),
        String("az-key"),
        String(_S3_ENDPOINT),
        String(_AZURE_ENDPOINT),
        String("lake"),
        String("az://box"),
        String("s3://"),
        String("az://"),
    ]
    var names: List[String] = [String("trips"), String("boxed")]
    for n in range(len(names)):
        var bytes = bound_source_bytes(s, names[n])
        assert_true(_has(bytes, names[n]), names[n] + ": the bytes name the binding")
        for i in range(len(held)):
            assert_false(
                _has(bytes, held[i]),
                names[n] + ": the bytes hold '" + held[i] + "'",
            )


# ---- plans built from the bytes ----------------------------------------------


def test_a_plan_built_from_s3_bound_source_bytes_runs_like_sql() raises:
    var s = _session()
    _bind_s3(s)
    var plan = _plan_bytes(s, "trips")
    assert_true(
        _has_bytes(plan, bound_source_bytes(s, "trips")),
        "the plan's scan is the answered source",
    )
    var want = _range(0, 40) + _range(100, 9)
    _same(
        _sorted(_ints(plan_result_with(s, plan^, _connectors()), 0)),
        want,
        "the plan of trips",
    )
    var sql = sql_result_with(s, "SELECT id FROM trips", RunControl(), _connectors())
    _same(_sorted(_ints(sql, 0)), want, "the SQL of trips")


def test_a_plan_built_from_azure_bound_source_bytes_runs() raises:
    var s = _session()
    _bind_azure(s)
    var plan = _plan_bytes(s, "boxed")
    assert_true(
        _has_bytes(plan, bound_source_bytes(s, "boxed")),
        "the plan's scan is the answered source",
    )
    _same(
        _sorted(_ints(plan_result_with(s, plan^, _connectors()), 0)),
        _range(0, 40),
        "the plan of boxed",
    )


def test_a_local_binding_answers_its_local_source() raises:
    var path = _write(test_tmpdir() + "/bound_source_local", "c.parquet", _bytes_c())
    var s = Session()
    add_sql_binding_with(
        s,
        "rows",
        _source(path, "", "", ""),
        KOMIRA_BIND_SESSION,
        _connectors(),
    )
    var wire = _decoded(s, "rows")
    assert_equal(len(wire.paths), 1)
    assert_equal(wire.paths[0], path)
    assert_true(wire.fs_is_local)
    assert_false(Bool(wire.bound_source))
    var plan = _plan_bytes(s, "rows")
    assert_true(_has_bytes(plan, bound_source_bytes(s, "rows")), "the plan's scan is the answered source")
    var fresh = Session()
    _same(
        _sorted(_ints(plan_result(fresh, plan^), 0)),
        _range(500, 3),
        "the plan of rows on a session that bound nothing",
    )


# ---- refusals ----------------------------------------------------------------


def test_an_unbound_name_is_refused_by_name() raises:
    var s = _session()
    assert_equal(
        _refusal(s, "trips"),
        String(BIND_NAME_UNBOUND)
        + ": no source is bound to 'trips'; no name is bound; bind the name first",
    )
    _bind_s3(s)
    _bind_azure(s)
    assert_equal(
        _refusal(s, "other"),
        String(BIND_NAME_UNBOUND)
        + ": no source is bound to 'other'; bound names: boxed, trips; bind the"
        " name first",
    )


def test_a_table_that_is_not_parquet_is_refused_by_name() raises:
    var path = test_tmpdir() + "/bound_source_csv"
    makedirs(path, exist_ok=True)
    var file = path + "/k.csv"
    var fh = open(file, "w")
    fh.write("k\n1\n2\n")
    fh^.close()
    var s = Session()
    register_csv(s, "plain", file, UInt8(ord(",")), True, False)
    assert_equal(
        _refusal(s, "plain"),
        String(BIND_SOURCE_UNSUPPORTED)
        + ": bound_source name=plain: the table is not a Parquet source, and only"
        " a Parquet source is answered as a WireParquetSource",
    )


def test_binding_a_name_again_answers_the_new_source() raises:
    var s = _session()
    _bind_s3(s)
    assert_equal(len(_decoded(s, "trips").paths), 2)
    add_sql_binding_with(
        s,
        "trips",
        _source("s3://lake/t/b.parquet", "s3-etl", _S3_ENDPOINT, "us-east-1"),
        KOMIRA_BIND_SESSION,
        _connectors(),
    )
    var wire = _decoded(s, "trips")
    assert_equal(len(wire.paths), 1)
    assert_equal(wire.paths[0], "t/b.parquet")
    assert_true(wire.bound_source.value() == "trips")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
