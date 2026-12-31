# =============================================================================
# libkomira: a URL where a local file path is read is refused by name
# =============================================================================
#
# The query is parsed and bound in this process by komira_sql_door's `SqlDoor`,
# whose binder refuses each URL before a plan exists, so no plan reaches
# libkomira's `komira_plan_stream`.
#
# What each test proves (every refusal is at step `bind`, the reason compared
# by exact equality, the URL spelled as written):
#   * test_a_store_url_read_as_parquet_is_refused: `FROM 's3://..parquet'`,
#     `read_parquet` of an object and of a glob URL, and an upper-case scheme
#     name the add_sql_binding spelling and keep the URL as written.
#   * test_a_store_url_read_as_csv_is_refused: read_csv, read_csv_auto and
#     `FROM '..csv'` say CSV objects are not read from an object store yet.
#   * test_a_store_url_read_as_json_is_refused: read_json, read_json_auto,
#     read_ndjson and `FROM '..ndjson'` say the same for JSON.
#   * test_a_store_url_read_as_avro_is_refused: read_avro says it for Avro.
#   * test_every_store_scheme_is_refused: gs, abfss, s3a and gcs.
#   * test_other_schemes_are_refused_as_no_store_reads_them: https and file.
#   * test_a_url_in_every_kind_of_relation_is_refused: a CTE, a derived table,
#     an IN subquery, the second relation of a JOIN and the second arm of a
#     UNION ALL.
#   * test_a_copy_source_that_is_a_url_is_refused: COPY (SELECT ..) TO a local
#     file is refused with the read refusal.
#   * test_a_local_path_holding_scheme_separator_after_a_slash_is_a_path: the
#     refusal is the missing file's, not STORAGE_URL_REFUSED.
#   * test_iceberg_scan_keeps_its_own_refusal_of_a_scheme:
#     ICEBERG_PATH_UNSUPPORTED.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatchBuilder, SchemaBuilder
from komira_sql_door import STEP_BIND, SqlDoor
from parquet_writer.record_batch_writer import write_record_batch_to_parquet_bytes
from runtime_paths import test_tmpdir

comptime _HEAD: String = "STORAGE_URL_REFUSED: '"
comptime _MID: String = "' is a URL, and a local file path is read here; "
comptime _BINDING: String = (
    "bind the objects to a name with add_sql_binding and a files source of"
    " this URL (komira.files in Python), then query the name"
)


def _new_context() raises -> SqlDoor:
    return SqlDoor.open(workers=2)


def _refusal_of(mut ctx: SqlDoor, sql: String) raises -> String:
    var out = ctx.ask(sql)
    assert_true(out.refused(), "expected a refusal: " + sql)
    assert_equal(out.step, STEP_BIND, sql)
    assert_false(Bool(out.table))
    return String(out.reason)


def _local_file() raises -> String:
    """A Parquet file under `test_tmpdir()` with one INT64 column `id`; its
    path."""
    var ids = PrimitiveArray[DType.int64].allocate(2)
    ids.set(0, 1)
    ids.set(1, 2)
    var sb = SchemaBuilder()
    var rb = RecordBatchBuilder()
    sb.add_field(Field("id", ArrowType.INT64, False))
    rb.add_column(Column.from_primitive[DType.int64](ids^))
    var bytes = write_record_batch_to_parquet_bytes(rb.build(sb.build()))
    var path = test_tmpdir() + "/local.parquet"
    var fh = open(path, "w")
    fh.write_bytes(Span(bytes))
    fh^.close()
    return path^


def _parquet(url: String) -> String:
    return String(_HEAD) + url + String(_MID) + String(_BINDING)


def _not_read(url: String, format: String) -> String:
    return (
        String(_HEAD) + url + String(_MID) + format
        + " objects are not read from an object store yet"
    )


def _no_store(url: String, scheme: String) -> String:
    return (
        String(_HEAD) + url + String(_MID)
        + "no store of this library reads '" + scheme + "://' locations"
    )


def test_a_store_url_read_as_parquet_is_refused() raises:
    var ctx = _new_context()
    var url = String("s3://b/k.parquet")
    assert_equal(_refusal_of(ctx, "SELECT * FROM '" + url + "'"), _parquet(url))
    assert_equal(
        _refusal_of(ctx, "SELECT * FROM read_parquet('" + url + "')"),
        _parquet(url),
    )
    var glob = String("s3://b/p/*.parquet")
    assert_equal(
        _refusal_of(ctx, "SELECT * FROM read_parquet('" + glob + "')"),
        _parquet(glob),
    )
    var upper = String("S3://b/k.parquet")
    assert_equal(
        _refusal_of(ctx, "SELECT * FROM read_parquet('" + upper + "')"),
        _parquet(upper),
    )


def test_a_store_url_read_as_csv_is_refused() raises:
    var ctx = _new_context()
    var url = String("s3://b/k.csv")
    assert_equal(
        _refusal_of(ctx, "SELECT * FROM read_csv('" + url + "')"),
        _not_read(url, "CSV"),
    )
    assert_equal(
        _refusal_of(ctx, "SELECT * FROM read_csv_auto('" + url + "')"),
        _not_read(url, "CSV"),
    )
    assert_equal(
        _refusal_of(ctx, "SELECT * FROM '" + url + "'"), _not_read(url, "CSV")
    )


def test_a_store_url_read_as_json_is_refused() raises:
    var ctx = _new_context()
    var url = String("s3://b/k.json")
    assert_equal(
        _refusal_of(ctx, "SELECT * FROM read_json('" + url + "')"),
        _not_read(url, "JSON"),
    )
    assert_equal(
        _refusal_of(ctx, "SELECT * FROM read_json_auto('" + url + "')"),
        _not_read(url, "JSON"),
    )
    assert_equal(
        _refusal_of(ctx, "SELECT * FROM read_ndjson('" + url + "')"),
        _not_read(url, "JSON"),
    )
    var nd = String("s3://b/k.ndjson")
    assert_equal(
        _refusal_of(ctx, "SELECT * FROM '" + nd + "'"), _not_read(nd, "JSON")
    )


def test_a_store_url_read_as_avro_is_refused() raises:
    var ctx = _new_context()
    var url = String("az://c/k.avro")
    assert_equal(
        _refusal_of(ctx, "SELECT * FROM read_avro('" + url + "')"),
        _not_read(url, "Avro"),
    )


def test_every_store_scheme_is_refused() raises:
    var ctx = _new_context()
    var urls: List[String] = [
        "gs://b/k.parquet",
        "abfss://c@a.dfs.core.windows.net/k.parquet",
        "s3a://b/k.parquet",
        "gcs://b/k.parquet",
    ]
    for i in range(len(urls)):
        assert_equal(
            _refusal_of(ctx, "SELECT * FROM read_parquet('" + urls[i] + "')"),
            _parquet(urls[i]),
        )


def test_other_schemes_are_refused_as_no_store_reads_them() raises:
    var ctx = _new_context()
    var http = String("https://example.com/k.parquet")
    assert_equal(
        _refusal_of(ctx, "SELECT * FROM read_parquet('" + http + "')"),
        _no_store(http, "https"),
    )
    var file = String("file:///tmp/k.parquet")
    assert_equal(
        _refusal_of(ctx, "SELECT * FROM read_parquet('" + file + "')"),
        _no_store(file, "file"),
    )
    var csv = String("https://example.com/k.csv")
    assert_equal(
        _refusal_of(ctx, "SELECT * FROM read_csv('" + csv + "')"),
        _no_store(csv, "https"),
    )


def test_a_url_in_every_kind_of_relation_is_refused() raises:
    var ctx = _new_context()
    var url = String("s3://b/k.parquet")
    var want = _parquet(url)
    var local = _local_file()
    var sqls: List[String] = [
        "WITH c AS (SELECT * FROM read_parquet('" + url + "')) SELECT * FROM c",
        "SELECT * FROM (SELECT * FROM read_parquet('" + url + "')) AS d",
        "SELECT * FROM read_parquet('" + local + "') AS a WHERE a.id IN"
        " (SELECT id FROM read_parquet('" + url + "'))",
        "SELECT * FROM read_parquet('" + local + "') AS a JOIN"
        " read_parquet('" + url + "') AS b ON a.id = b.id",
        "SELECT id FROM read_parquet('" + local + "') UNION ALL SELECT id FROM"
        " read_parquet('" + url + "')",
    ]
    for i in range(len(sqls)):
        assert_equal(_refusal_of(ctx, sqls[i]), want, sqls[i])


def test_a_copy_source_that_is_a_url_is_refused() raises:
    var ctx = _new_context()
    var url = String("s3://b/k.parquet")
    assert_equal(
        _refusal_of(
            ctx,
            "COPY (SELECT * FROM '" + url + "') TO '" + test_tmpdir()
            + "/out.parquet'",
        ),
        _parquet(url),
    )


def test_a_local_path_holding_scheme_separator_after_a_slash_is_a_path() raises:
    var ctx = _new_context()
    var path = test_tmpdir() + "/dir/a://b.parquet"
    var reason = _refusal_of(ctx, "SELECT * FROM read_parquet('" + path + "')")
    assert_false(reason.startswith("STORAGE_URL_REFUSED"), reason)


def test_iceberg_scan_keeps_its_own_refusal_of_a_scheme() raises:
    var ctx = _new_context()
    var reason = _refusal_of(ctx, "SELECT * FROM iceberg_scan('s3://b/db/t')")
    assert_true(reason.startswith("ICEBERG_PATH_UNSUPPORTED"), reason)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
