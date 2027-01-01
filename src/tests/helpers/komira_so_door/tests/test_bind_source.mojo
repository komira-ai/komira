# A plan of a source bound on the session, run by the plan door of libkomira.
#
# The file loads the built libkomira and links no engine: a session is opened
# on it (`SoSession`), a source is bound by name (`bind_source`, the call
# `komira_bind_source`) on a fake S3 or Azure store, and the plan is a
# scan of the bound source carrying that name (`WireParquetSource.bound_source`),
# run with komira_plan_stream. The stores are komira_test_fake_s3's and
# komira_test_fake_azure's in-memory fakes served on a loopback port
# (`LoopbackStore`); a source names the endpoint of its store, and libkomira
# dials it with its own connector. Requests are signed with the wall clock; the
# fakes check the key id and the account, not the time. The plan is built in
# this process: the keys and the schema of the bound source are the bytes
# komira_bound_source answers, spliced into the scan of a template plan
# (`plan_to_bytes`, as a frontend that bound the source writes it).
#
# What each test proves (each through libkomira, over the fakes on loopback):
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
#   * test_a_bound_plan_renders_with_its_store: komira_plan_render with the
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
from arrow.table import Table
from komira_so_session import KOMIRA_BIND_SESSION, SoSession
from komira_so_stores import LoopbackStore
from file_binding.read_options import HIVE_PARTITIONING_ON
from komira_test_fake_azure import FakeAzureConnector
from komira_test_fake_s3 import FakeS3Connector
from parquet_footers.parquet_files import resolve_parquet_source
from parquet_footers.parquet_footers import ParquetFooters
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

# The constants of komira.h (src/so/abi/komira.tsv): the credential kinds and
# fields, the Hive mode and the steps a refusal is recorded at.
comptime KOMIRA_CRED_AWS_KEYS = Int32(1)
comptime KOMIRA_CRED_AZURE_KEY = Int32(5)
comptime KOMIRA_FIELD_KEY_ID = Int32(1)
comptime KOMIRA_FIELD_SECRET = Int32(2)
comptime KOMIRA_FIELD_ACCOUNT = Int32(7)
comptime KOMIRA_FIELD_KEY = Int32(8)
comptime KOMIRA_HIVE_ON = Int32(1)
comptime KOMIRA_STEP_NONE = 0
comptime KOMIRA_STEP_EXECUTE = 5

comptime _RIGHT_KEY = "AKIDRIGHT"
comptime _WRONG_KEY = "AKIDWRONG"
comptime _SECRET = "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"
comptime _ACCOUNT = "devstoreaccount1"
comptime _AZURE_KEY = "VGhpcyBpcyBhIGZha2Uga2V5IGZvciB0ZXN0aW5nIDEyMzQ1Njc4OTAxMjMK"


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


def _s3_store() raises -> LoopbackStore[FakeS3Connector]:
    return LoopbackStore[FakeS3Connector](_mk_s3())


def _azure_store() raises -> LoopbackStore[FakeAzureConnector]:
    return LoopbackStore[FakeAzureConnector](_mk_azure())


# ---- the session -------------------------------------------------------------


def _seal_aws(mut s: SoSession, name: String, key_id: String) raises:
    var id = s.credential_add(KOMIRA_CRED_AWS_KEYS, name)
    s.credential_set(id, KOMIRA_FIELD_KEY_ID, key_id)
    s.credential_set(id, KOMIRA_FIELD_SECRET, String(_SECRET))
    s.credential_seal(id, KOMIRA_BIND_SESSION)


def _seal_azure_key(mut s: SoSession, name: String) raises:
    var id = s.credential_add(KOMIRA_CRED_AZURE_KEY, name)
    s.credential_set(id, KOMIRA_FIELD_ACCOUNT, String(_ACCOUNT))
    s.credential_set(id, KOMIRA_FIELD_KEY, String(_AZURE_KEY))
    s.credential_seal(id, KOMIRA_BIND_SESSION)


def _session() raises -> SoSession:
    """A session with AwsKeys `s3-etl` (the right key) and AzureKey
    `az-key`."""
    var s = SoSession.open()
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


def _bind_s3(mut s: SoSession, endpoint: String) raises:
    """`trips`: the glob s3://lake/t/*.parquet, read with `s3-etl`."""
    s.bind_source(
        "trips",
        _source("s3://lake/t/*.parquet", "s3-etl", endpoint, "us-east-1"),
        KOMIRA_BIND_SESSION,
    )


def _bind_azure(mut s: SoSession, endpoint: String) raises:
    """`boxed`: the blob az://box/t/a.parquet, read with `az-key`."""
    s.bind_source(
        "boxed",
        _source("az://box/t/a.parquet", "az-key", endpoint, ""),
        KOMIRA_BIND_SESSION,
    )


# ---- the plan ----------------------------------------------------------------


def _schema() raises -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, False))
    return sb.build()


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


def _bound_plan_bytes(mut s: SoSession, name: String) raises -> List[UInt8]:
    """The bytes of a scan of the source bound as `name`, carrying the name: the
    source komira_bound_source answers (its keys and schema, `bound_source`
    set, `fs_is_local` false) in place of the source of the scan of a template
    plan written here, as a frontend that bound the source writes it."""
    var wire = decode_proto[WireParquetSource](s.bound_source(name))
    var template = LogicalPlan.scan_from_source(
        SourceVariant(ParquetSource(String("template.parquet"), _schema())),
        _schema(),
    )
    var env = decode_proto[WirePlanEnvelope](plan_to_bytes(template))
    var plan = env.plan.take()
    var scan = plan.scan[0].copy()
    var source = scan.source.take()
    source.parquet = Optional(wire^)
    scan.source = Optional(source^)
    plan.scan[0] = scan^
    env.plan = Optional(plan^)
    return encode_proto[WirePlanEnvelope](env)


def _ints(result: Table, column: Int) raises -> List[Int]:
    var out = List[Int]()
    for b in range(result.num_chunks()):
        ref batch = result.chunk(b)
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
    var store = _s3_store()
    var s = _session()
    _bind_s3(s, store.endpoint())
    var want = _range(0, 40) + _range(100, 9)
    var plan = _bound_plan_bytes(s, "trips")
    var got = _sorted(_ints(s.door.run(plan), 0))
    _same(got, want, "the plan of trips")
    _ = store^.stop()


def test_a_plan_reads_a_bound_azure_source() raises:
    var store = _azure_store()
    var s = _session()
    _bind_azure(s, store.endpoint())
    var plan = _bound_plan_bytes(s, "boxed")
    _same(
        _sorted(_ints(s.door.run(plan), 0)),
        _range(0, 40),
        "the plan of boxed",
    )
    _ = store^.stop()


def test_the_plan_bytes_hold_no_credential_value() raises:
    var s3 = _s3_store()
    var azure = _azure_store()
    var s = _session()
    _bind_s3(s, s3.endpoint())
    _bind_azure(s, azure.endpoint())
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
        s3.endpoint(),
        azure.endpoint(),
    ]
    for p in range(len(plans)):
        assert_true(_has(plans[p], names[p]), names[p] + ": the bytes name the source")
        for i in range(len(secrets)):
            assert_false(
                _has(plans[p], secrets[i]),
                names[p] + ": the plan bytes hold '" + secrets[i] + "'",
            )
    _ = s3^.stop()
    _ = azure^.stop()


def test_a_plan_reads_the_value_sealed_when_it_runs() raises:
    var store = _s3_store()
    var s = _session()
    _bind_s3(s, store.endpoint())
    var bytes = _bound_plan_bytes(s, "trips")
    _seal_aws(s, "s3-etl", _WRONG_KEY)
    var refused = s.door.refusal(bytes)
    assert_true(refused.message.startswith("execute: "), refused.message)
    assert_true("StoreError[PERMISSION_DENIED]" in refused.message, refused.message)
    assert_false(_WRONG_KEY in refused.message, refused.message)
    assert_false(_SECRET in refused.message, refused.message)
    assert_equal(refused.step, KOMIRA_STEP_EXECUTE)
    _seal_aws(s, "s3-etl", _RIGHT_KEY)
    assert_equal(len(_ints(s.door.run(bytes), 0)), 49)
    _ = store^.stop()


def test_an_unbound_name_is_refused_at_decode() raises:
    var store = _s3_store()
    var authoring = _session()
    _bind_s3(authoring, store.endpoint())
    var bytes = _bound_plan_bytes(authoring, "trips")
    var fresh = _session()
    var refused = fresh.door.refusal(bytes)
    var want = (
        String("decode: ")
        + BIND_NAME_UNBOUND
        + ": no source is bound to 'trips'; no name is bound; bind the name"
        + " first"
    )
    assert_equal(refused.message, want)
    assert_equal(fresh.last_error().message, want)
    assert_equal(fresh.last_error().code, String(BIND_NAME_UNBOUND))
    assert_equal(fresh.last_error().step, KOMIRA_STEP_NONE)
    _bind_s3(fresh, store.endpoint())
    assert_equal(len(_ints(fresh.door.run(bytes), 0)), 49)
    _ = store^.stop()


def test_a_bound_plan_renders_with_its_store() raises:
    var store = _s3_store()
    var s = _session()
    _bind_s3(s, store.endpoint())
    var plan = _bound_plan_bytes(s, "trips")
    var text = s.plan_render(plan)
    assert_true("fs=s3://lake" in text, text)
    _ = store^.stop()


# ---- Hive Parquet from komira_parquet_source's facts -------------------------


def test_a_plan_reads_hive_parquet_from_komira_parquet_source_facts() raises:
    var dir = test_tmpdir() + "/bind_source_hive"
    _ = _write(dir + "/year=2027", "a.parquet", _bytes_c())
    _ = _write(dir + "/year=2028", "b.parquet", _bytes_b())
    var authoring = SoSession.open()
    var facts = decode_proto[WireParquetSource](
        authoring.door.parquet_source(dir, KOMIRA_HIVE_ON)
    )
    var source = resolve_parquet_source(
        ParquetFooters(), dir, HIVE_PARTITIONING_ON, True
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

    var fresh = SoSession.open()
    var result = fresh.door.run(bytes)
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
