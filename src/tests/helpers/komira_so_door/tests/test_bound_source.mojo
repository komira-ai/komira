# komira_bound_source on libkomira: the WireParquetSource of a table bound on the
# session, and the plan a frontend builds from it.
#
# The file loads the built libkomira and links no engine. Each test runs on one
# session of it (`SoSession`; the plan of a local file runs on a second one),
# reads a statement's or a plan's answer as an arrow Table and a refusal as
# komira_last_error's text (`SoRefusal`).
#
# Tables are bound by name (komira_add_sql_binding) on the in-memory S3 and Azure
# fakes of komira_test_fake_s3 and komira_test_fake_azure, each served on
# 127.0.0.1 by a `LoopbackStore` whose endpoint the source names, or from a
# local file. The plan is a scan of the table: the bytes komira_bound_source
# answers are spliced into the scan of a plan written in this process
# (`plan_to_bytes`), and the plan is run by libkomira over the same fakes.
#
# What each test proves (each through libkomira, over the fakes on loopback):
#   * test_an_s3_binding_answers_its_keys_schema_and_name: the bytes of the glob
#     bound as `trips` decode to its two sorted keys, the `id` column,
#     `bound_source` = the name asked for (in any case it was asked),
#     `fs_is_local` false.
#   * test_the_bytes_of_a_binding_hold_no_store_or_credential: the bytes hold none
#     of the key id, the secret, the credential name, the endpoint, the bucket or
#     the Azure account and key.
#   * test_a_plan_built_from_s3_bound_source_bytes_runs_like_sql: a plan whose
#     scan source is the bytes answers the rows SQL answers.
#   * test_a_plan_built_from_azure_bound_source_bytes_runs: the same for an Azure
#     blob.
#   * test_a_local_binding_answers_its_local_source: the bytes of a local file
#     bound by name carry its path, `fs_is_local` true and no `bound_source`, and
#     a plan whose scan source they are runs on a session that bound nothing.
#
# That the bytes are the scan source a frontend writes from the session's
# catalog needs the catalog, which no C call shows: src/so's test_store_fs
# holds it (test_bound_source_bytes_are_the_catalogs_scan_source).
#   * test_an_unbound_name_is_refused_by_name: the refusal is BIND_NAME_UNBOUND,
#     word for word, with the sorted names the session binds when it binds some.
#   * test_a_table_that_is_not_parquet_is_refused_by_name: a CSV table is
#     BIND_SOURCE_UNSUPPORTED naming the table, word for word.
#   * test_binding_a_name_again_answers_the_new_source: the same name bound to
#     another glob answers the new keys.
from std.os import makedirs
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatch, RecordBatchBuilder, Schema, SchemaBuilder
from arrow.table import Table
from komira_so_session import COMMA, KOMIRA_BIND_SESSION, SoSession
from komira_so_stores import LoopbackStore
from komira_test_fake_azure import FakeAzureConnector
from komira_test_fake_s3 import FakeS3Connector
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

# The credential kinds and fields of komira.h (src/so/abi/komira.tsv):
# KOMIRA_CRED_AWS_KEYS, KOMIRA_CRED_AZURE_KEY, KOMIRA_FIELD_KEY_ID,
# KOMIRA_FIELD_SECRET, KOMIRA_FIELD_ACCOUNT and KOMIRA_FIELD_KEY.
comptime KOMIRA_CRED_AWS_KEYS: Int32 = 1
comptime KOMIRA_CRED_AZURE_KEY: Int32 = 5
comptime KOMIRA_FIELD_KEY_ID: Int32 = 1
comptime KOMIRA_FIELD_SECRET: Int32 = 2
comptime KOMIRA_FIELD_ACCOUNT: Int32 = 7
comptime KOMIRA_FIELD_KEY: Int32 = 8
# The refusal code of a table that is not a Parquet source, as the message of
# its refusal starts.
comptime BIND_SOURCE_UNSUPPORTED = "BIND_SOURCE_UNSUPPORTED"

comptime _RIGHT_KEY = "AKIDRIGHT"
comptime _SECRET = "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"
comptime _ACCOUNT = "devstoreaccount1"
comptime _AZURE_KEY = "VGhpcyBpcyBhIGZha2Uga2V5IGZvciB0ZXN0aW5nIDEyMzQ1Njc4OTAxMjMK"

comptime _S3Store = LoopbackStore[FakeS3Connector]
comptime _AzureStore = LoopbackStore[FakeAzureConnector]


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


def _mk_s3() raises -> _S3Store:
    """Bucket `lake`: t/a.parquet and t/b.parquet; requests must be signed
    with AKIDRIGHT. Served on loopback."""
    var c = FakeS3Connector(key_id=_RIGHT_KEY)
    c.seed_bytes("t/a.parquet", _bytes_a())
    c.seed_bytes("t/b.parquet", _bytes_b())
    return _S3Store(c^)


def _mk_azure() raises -> _AzureStore:
    """Container `box`: t/a.parquet. Served on loopback."""
    var c = FakeAzureConnector()
    c.seed("box", "t/a.parquet", _bytes_a())
    return _AzureStore(c^)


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


def _bind_s3(mut s: SoSession, s3: _S3Store) raises:
    """`trips`: the glob s3://lake/t/*.parquet, read with `s3-etl`."""
    s.add_sql_binding(
        "trips",
        _source("s3://lake/t/*.parquet", "s3-etl", s3.endpoint(), "us-east-1"),
        KOMIRA_BIND_SESSION,
    )


def _bind_azure(mut s: SoSession, azure: _AzureStore) raises:
    """`boxed`: the blob az://box/t/a.parquet, read with `az-key`."""
    s.add_sql_binding(
        "boxed",
        _source("az://box/t/a.parquet", "az-key", azure.endpoint(), ""),
        KOMIRA_BIND_SESSION,
    )


# ---- helpers -----------------------------------------------------------------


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


def _schema() raises -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field("id", ArrowType.INT64, False))
    return sb.build()


def _plan_bytes(mut s: SoSession, name: String) raises -> List[UInt8]:
    """The bytes of a scan of the table `name`, as a frontend writes it from the
    bytes komira_bound_source answers: the answered WireParquetSource is the
    source of the scan of a plan written here."""
    var source = decode_proto[WireParquetSource](s.bound_source(name))
    var template = LogicalPlan.scan_from_source(
        SourceVariant(ParquetSource(String("template.parquet"), _schema())), _schema()
    )
    var env = decode_proto[WirePlanEnvelope](plan_to_bytes(template))
    env.plan.value().scan[0].source.value().parquet = Optional(source^)
    return encode_proto(env)


def _refusal(mut s: SoSession, name: String) raises -> String:
    """The message komira_bound_source refuses `name` with; raises when it
    answers."""
    return s.bound_source_refusal(name).message.copy()


def _decoded(mut s: SoSession, name: String) raises -> WireParquetSource:
    return decode_proto[WireParquetSource](s.bound_source(name))


# ---- the bytes ---------------------------------------------------------------


def test_an_s3_binding_answers_its_keys_schema_and_name() raises:
    var s = _session()
    var s3 = _mk_s3()
    _bind_s3(s, s3)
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
    _ = s3^.stop()


def test_the_bytes_of_a_binding_hold_no_store_or_credential() raises:
    var s = _session()
    var s3 = _mk_s3()
    var azure = _mk_azure()
    _bind_s3(s, s3)
    _bind_azure(s, azure)
    var held: List[String] = [
        String(_RIGHT_KEY),
        String(_SECRET),
        String(_ACCOUNT),
        String(_AZURE_KEY),
        String("s3-etl"),
        String("az-key"),
        s3.endpoint(),
        azure.endpoint(),
        String("lake"),
        String("az://box"),
        String("s3://"),
        String("az://"),
    ]
    var names: List[String] = [String("trips"), String("boxed")]
    for n in range(len(names)):
        var bytes = s.bound_source(names[n])
        assert_true(_has(bytes, names[n]), names[n] + ": the bytes name the binding")
        for i in range(len(held)):
            assert_false(
                _has(bytes, held[i]),
                names[n] + ": the bytes hold '" + held[i] + "'",
            )
    _ = s3^.stop()
    _ = azure^.stop()


# ---- plans built from the bytes ----------------------------------------------


def test_a_plan_built_from_s3_bound_source_bytes_runs_like_sql() raises:
    var s = _session()
    var s3 = _mk_s3()
    _bind_s3(s, s3)
    var plan = _plan_bytes(s, "trips")
    var want = _range(0, 40) + _range(100, 9)
    _same(
        _sorted(_ints(s.door.run(plan), 0)),
        want,
        "the plan of trips",
    )
    var sql = s.sql("SELECT id FROM trips")
    _same(_sorted(_ints(sql, 0)), want, "the SQL of trips")
    _ = s3^.stop()


def test_a_plan_built_from_azure_bound_source_bytes_runs() raises:
    var s = _session()
    var azure = _mk_azure()
    _bind_azure(s, azure)
    var plan = _plan_bytes(s, "boxed")
    _same(
        _sorted(_ints(s.door.run(plan), 0)),
        _range(0, 40),
        "the plan of boxed",
    )
    _ = azure^.stop()


def test_a_local_binding_answers_its_local_source() raises:
    var path = _write(test_tmpdir() + "/bound_source_local", "c.parquet", _bytes_c())
    var s = SoSession.open()
    s.add_sql_binding("rows", _source(path, "", "", ""), KOMIRA_BIND_SESSION)
    var wire = _decoded(s, "rows")
    assert_equal(len(wire.paths), 1)
    assert_equal(wire.paths[0], path)
    assert_true(wire.fs_is_local)
    assert_false(Bool(wire.bound_source))
    var plan = _plan_bytes(s, "rows")
    var fresh = SoSession.open()
    _same(
        _sorted(_ints(fresh.door.run(plan), 0)),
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
    var s3 = _mk_s3()
    var azure = _mk_azure()
    _bind_s3(s, s3)
    _bind_azure(s, azure)
    assert_equal(
        _refusal(s, "other"),
        String(BIND_NAME_UNBOUND)
        + ": no source is bound to 'other'; bound names: boxed, trips; bind the"
        " name first",
    )
    _ = s3^.stop()
    _ = azure^.stop()


def test_a_table_that_is_not_parquet_is_refused_by_name() raises:
    var path = test_tmpdir() + "/bound_source_csv"
    makedirs(path, exist_ok=True)
    var file = path + "/k.csv"
    var fh = open(file, "w")
    fh.write("k\n1\n2\n")
    fh^.close()
    var s = SoSession.open()
    s.register_csv("plain", file, COMMA, True, False)
    assert_equal(
        _refusal(s, "plain"),
        String(BIND_SOURCE_UNSUPPORTED)
        + ": bound_source name=plain: the table is not a Parquet source, and only"
        " a Parquet source is answered as a WireParquetSource",
    )


def test_binding_a_name_again_answers_the_new_source() raises:
    var s = _session()
    var s3 = _mk_s3()
    _bind_s3(s, s3)
    assert_equal(len(_decoded(s, "trips").paths), 2)
    s.add_sql_binding(
        "trips",
        _source("s3://lake/t/b.parquet", "s3-etl", s3.endpoint(), "us-east-1"),
        KOMIRA_BIND_SESSION,
    )
    var wire = _decoded(s, "trips")
    assert_equal(len(wire.paths), 1)
    assert_equal(wire.paths[0], "t/b.parquet")
    assert_true(wire.bound_source.value() == "trips")
    _ = s3^.stop()


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
