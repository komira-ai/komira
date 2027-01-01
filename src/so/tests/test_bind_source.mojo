# A plan of a source bound on the session, run by the plan door.
#
# A source is bound by name (`bind_source_with`, what `komira_bind_source`
# does) on the fake S3 and Azure stores of test_bind_source_stores; the plan
# is a scan of the bound source carrying that name (`ParquetSource.bound_source`), serialized with `plan_to_bytes` and run
# with `plan_result_with` over the same fakes.
#
# What each test proves:
#   * test_a_plan_reads_a_bound_s3_source_with_its_credential: a plan of an
#     S3 glob bound under `trips` with AwsKeys `s3-etl` answers both objects'
#     rows through the plan door.
#   * test_a_plan_reads_a_bound_azure_source: the same for an Azure blob read
#     with an AzureKey.
#   * test_the_plan_bytes_hold_no_credential_value: the bytes of those plans
#     hold the bound name and none of the key id, the secret, the Azure account
#     key, the credential names or the endpoints.
#   * test_a_plan_reads_the_value_sealed_when_it_runs: the credential is read
#     when the plan runs: sealed again with a wrong key, the same bytes are
#     refused at `execute` with the store's PERMISSION_DENIED and no secret in
#     the message; sealed again with the right key, they answer again.
#   * test_an_unbound_name_is_refused_at_decode: the bytes run on a session
#     that bound nothing are refused at `decode` with `BIND_NAME_UNBOUND`,
#     word for word, recorded with its code and step; once that session binds
#     the name the same bytes answer.
#   * test_a_bound_plan_renders_with_its_store: `plan_render_text` with the
#     session's bindings prints the bound bucket.
#   * test_a_plan_reads_hive_parquet_from_komira_parquet_source_facts: a local
#     Hive directory resolved as `komira_parquet_source` resolves it (the same
#     files and partition values as its bytes) runs through the plan door on a
#     fresh session with the partition column's values.
from std.os import makedirs
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatch, RecordBatchBuilder, Schema, SchemaBuilder
from aws_core import FixedClock
from file_binding.read_options import HIVE_PARTITIONING_ON
from parquet_footers.parquet_files import resolve_parquet_source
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
from plan_proto.plan import WireParquetSource, WirePlanEnvelope
from plan_wire import BIND_NAME_UNBOUND, plan_to_bytes
from proto_codec import decode_proto, encode_proto
from runtime_paths import test_tmpdir
from scan_source.parquet_source import ParquetSource
from scan_source.source_variant import SourceVariant
from sdk_exec.arrow_result import ArrowResult

from komira_test_fake_azure import FakeAzureConnector
from komira_test_fake_s3 import FakeS3Connector
from objectstore_gcs import FakeGcsStorageBackend
from so import (
    KOMIRA_BIND_SESSION,
    KOMIRA_CRED_AWS_KEYS,
    KOMIRA_CRED_AZURE_KEY,
    KOMIRA_FIELD_ACCOUNT,
    KOMIRA_FIELD_KEY,
    KOMIRA_FIELD_KEY_ID,
    KOMIRA_FIELD_SECRET,
    KOMIRA_HIVE_ON,
    KOMIRA_STEP_EXECUTE,
    KOMIRA_STEP_NONE,
    GcsAccess,
    Session,
    StoreConnectors,
    bind_source_with,
    parquet_source_bytes,
    plan_bound_sources,
    plan_render_text,
    plan_result,
    plan_result_with,
)

comptime _Connectors = StoreConnectors[
    FakeS3Connector, FakeAzureConnector, FakeGcsStorageBackend, FixedClock
]

comptime _RIGHT_KEY = "AKIDRIGHT"
comptime _WRONG_KEY = "AKIDWRONG"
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
    bind_source_with(
        s,
        "trips",
        _source("s3://lake/t/*.parquet", "s3-etl", _S3_ENDPOINT, "us-east-1"),
        KOMIRA_BIND_SESSION,
        _connectors(),
    )


def _bind_azure(mut s: Session) raises:
    """`boxed`: the blob az://box/t/a.parquet, read with `az-key`."""
    bind_source_with(
        s,
        "boxed",
        _source("az://box/t/a.parquet", "az-key", _AZURE_ENDPOINT, ""),
        KOMIRA_BIND_SESSION,
        _connectors(),
    )


# ---- the plan ----------------------------------------------------------------


def _scan_schema(source: ParquetSource) -> Schema:
    """The columns a scan of `source` yields: the files' data columns, then
    the Hive partition columns."""
    var data = source.schema()
    var sb = SchemaBuilder()
    for i in range(data.num_columns()):
        sb.add_field(data.field_at_unchecked(i))
    for i in range(len(source.partition_cols)):
        sb.add_field(source.partition_cols[i].copy())
    return sb.build()


def _bound_plan_bytes(s: Session, name: String) raises -> List[UInt8]:
    """The bytes of a scan of the source bound as `name`, carrying the name:
    the session's source (its keys, schema and store) with `bound_source`
    set, as a frontend that bound the source writes it."""
    var source = s.bound_sources.source_of(name)
    source.bound_source = name
    var schema = _scan_schema(source)
    var plan = LogicalPlan.scan_from_source(SourceVariant(source^), schema^)
    return plan_to_bytes(plan)


def _run(mut s: Session, var bytes: List[UInt8]) raises -> ArrowResult:
    return plan_result_with(s, bytes^, _connectors())


def _run_refusal(mut s: Session, var bytes: List[UInt8]) -> String:
    try:
        _ = plan_result_with(s, bytes^, _connectors())
    except e:
        return String(e)
    return String("<answered>")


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
    var needle = text.as_bytes()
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


# ---- reads -------------------------------------------------------------------


def test_a_plan_reads_a_bound_s3_source_with_its_credential() raises:
    var s = _session()
    _bind_s3(s)
    var want = _range(0, 40) + _range(100, 9)
    var got = _sorted(_ints(_run(s, _bound_plan_bytes(s, "trips")), 0))
    _same(got, want, "the plan of trips")


def test_a_plan_reads_a_bound_azure_source() raises:
    var s = _session()
    _bind_azure(s)
    _same(
        _sorted(_ints(_run(s, _bound_plan_bytes(s, "boxed")), 0)),
        _range(0, 40),
        "the plan of boxed",
    )


def test_the_plan_bytes_hold_no_credential_value() raises:
    var s = _session()
    _bind_s3(s)
    _bind_azure(s)
    var plans: List[List[UInt8]] = [
        _bound_plan_bytes(s, "trips"),
        _bound_plan_bytes(s, "boxed"),
    ]
    var names: List[String] = [String("trips"), String("boxed")]
    var secrets: List[String] = [
        String(_RIGHT_KEY),
        String(_SECRET),
        String(_ACCOUNT),
        String(_AZURE_KEY),
        String("s3-etl"),
        String("az-key"),
        String(_S3_ENDPOINT),
        String(_AZURE_ENDPOINT),
    ]
    for p in range(len(plans)):
        assert_true(_has(plans[p], names[p]), names[p] + ": the bytes name the source")
        for i in range(len(secrets)):
            assert_false(
                _has(plans[p], secrets[i]),
                names[p] + ": the plan bytes hold '" + secrets[i] + "'",
            )


def test_a_plan_reads_the_value_sealed_when_it_runs() raises:
    var s = _session()
    _bind_s3(s)
    var bytes = _bound_plan_bytes(s, "trips")
    _seal_aws(s, "s3-etl", _WRONG_KEY)
    var refused = _run_refusal(s, bytes.copy())
    assert_true(refused.startswith("execute: "), refused)
    assert_true("StoreError[PERMISSION_DENIED]" in refused, refused)
    assert_false(_WRONG_KEY in refused, refused)
    assert_false(_SECRET in refused, refused)
    assert_equal(s.last_error_step(), KOMIRA_STEP_EXECUTE)
    _seal_aws(s, "s3-etl", _RIGHT_KEY)
    assert_equal(len(_ints(_run(s, bytes^), 0)), 49)


def test_an_unbound_name_is_refused_at_decode() raises:
    var authoring = _session()
    _bind_s3(authoring)
    var bytes = _bound_plan_bytes(authoring, "trips")
    var fresh = _session()
    var refused = _run_refusal(fresh, bytes.copy())
    var want = (
        String("decode: ")
        + BIND_NAME_UNBOUND
        + ": no source is bound to 'trips'; no name is bound; bind the name"
        + " first"
    )
    assert_equal(refused, want)
    assert_equal(fresh.last_error(), want)
    assert_equal(fresh.last_error_code(), String(BIND_NAME_UNBOUND))
    assert_equal(fresh.last_error_step(), KOMIRA_STEP_NONE)
    _bind_s3(fresh)
    assert_equal(len(_ints(_run(fresh, bytes^), 0)), 49)


def test_a_bound_plan_renders_with_its_store() raises:
    var s = _session()
    _bind_s3(s)
    var text = plan_render_text(_bound_plan_bytes(s, "trips"), plan_bound_sources(s))
    assert_true("fs=s3://lake" in text, text)


# ---- Hive Parquet from komira_parquet_source's facts -------------------------


def test_a_plan_reads_hive_parquet_from_komira_parquet_source_facts() raises:
    var dir = test_tmpdir() + "/bind_source_hive"
    _ = _write(dir + "/year=2027", "a.parquet", _bytes_c())
    _ = _write(dir + "/year=2028", "b.parquet", _bytes_b())
    var authoring = Session()
    var facts = decode_proto[WireParquetSource](
        parquet_source_bytes(authoring, dir, KOMIRA_HIVE_ON)
    )
    var source = resolve_parquet_source(
        authoring.engine.footers, dir, HIVE_PARTITIONING_ON, True
    )
    var schema = _scan_schema(source)
    var plan = LogicalPlan.scan_from_source(SourceVariant(source^), schema^)
    var bytes = plan_to_bytes(plan)
    var env = decode_proto[WirePlanEnvelope](bytes.copy())
    ref wire = env.plan.value().scan[0].source.value().parquet.value()
    assert_equal(len(wire.paths), len(facts.paths))
    for i in range(len(facts.paths)):
        assert_equal(wire.paths[i], facts.paths[i], "path " + String(i))
        assert_equal(
            wire.partition_values[i].values[0],
            facts.partition_values[i].values[0],
            "partition value " + String(i),
        )
    assert_equal(wire.partition_cols[0].name, facts.partition_cols[0].name)

    var fresh = Session()
    var result = plan_result(fresh, bytes^)
    _same(
        _sorted(_ints(result, 0)),
        _range(100, 9) + _range(500, 3),
        "the files' ids",
    )
    var years = _sorted(_ints(result, 1))
    _same(
        years,
        [2027, 2027, 2027, 2028, 2028, 2028, 2028, 2028, 2028, 2028, 2028, 2028],
        "the partition column",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
