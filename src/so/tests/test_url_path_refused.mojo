# =============================================================================
# A URL given where a local file path is read: refused by name
# =============================================================================
#
# register_parquet, register_csv, register_json, parquet_schema_bytes,
# parquet_source_bytes, csv_binding_bytes and json_binding_bytes each take a
# local file path. A path that starts with a scheme is refused first, before
# the name, the mode or the file is looked at, with STORAGE_URL_REFUSED and a
# text that says what reads such a location instead.
#
# What each test holds:
#   * test_a_store_url_is_refused_for_each_parquet_call: an s3:// Parquet
#     location is refused by register_parquet, parquet_schema_bytes and
#     parquet_source_bytes with the text that points at add_sql_binding.
#   * test_a_url_is_refused_before_the_hive_mode: parquet_source_bytes with an
#     unknown hive mode and a URL is the URL's refusal; a valid mode gives the
#     same text.
#   * test_a_store_url_is_refused_for_csv_and_json: an s3:// CSV and a gs://
#     JSON location are refused by the register and binding calls with the
#     text that says those objects are not read from a store yet.
#   * test_another_scheme_is_refused_for_the_store_it_names: an https://
#     location, and a scheme in upper case, are refused as a scheme no store
#     reads, naming the scheme in lower case.
#   * test_a_refused_url_registers_no_table: after each register call refused,
#     the name is free (a local file registers under it) and the catalog held
#     nothing before; a path with `://` after a slash is a path, not a URL.
#
# The code and step a caller of the C surface reads (STORAGE_URL_REFUSED, bind)
# are held end to end by python/tests/run/test_url_refused.py.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from runtime_paths import test_tmpdir

from so import (
    Session,
    csv_binding_bytes,
    json_binding_bytes,
    parquet_schema_bytes,
    parquet_source_bytes,
    register_csv,
    register_json,
    register_parquet,
)

comptime PARQUET = "src/so/tests/fixtures/two_columns.parquet"
comptime COMMA = UInt8(ord(","))


def _parquet_text(url: String) -> String:
    return (
        "STORAGE_URL_REFUSED: '" + url + "' is a URL, and a local file path is"
        " read here; bind the objects to a name with add_sql_binding and a"
        " files source of this URL (komira.files in Python), then query the"
        " name"
    )


def _not_read_text(url: String, format: String) -> String:
    return (
        "STORAGE_URL_REFUSED: '" + url + "' is a URL, and a local file path is"
        " read here; " + format + " objects are not read from an object store"
        " yet"
    )


def _no_store_text(url: String, scheme: String) -> String:
    return (
        "STORAGE_URL_REFUSED: '" + url + "' is a URL, and a local file path is"
        " read here; no store of this library reads '" + scheme
        + "://' locations"
    )


def _register_parquet(mut s: Session, name: String, path: String) -> String:
    try:
        register_parquet(s, name, path)
    except e:
        return String(e)
    return String("<registered>")


def _register_csv(mut s: Session, name: String, path: String) -> String:
    try:
        register_csv(s, name, path, COMMA, True, False)
    except e:
        return String(e)
    return String("<registered>")


def _register_json(mut s: Session, name: String, path: String) -> String:
    try:
        register_json(s, name, path)
    except e:
        return String(e)
    return String("<registered>")


def _schema(path: String) -> String:
    try:
        _ = parquet_schema_bytes(path)
    except e:
        return String(e)
    return String("<answered>")


def _source(s: Session, path: String, mode: Int32) -> String:
    try:
        _ = parquet_source_bytes(s, path, mode)
    except e:
        return String(e)
    return String("<answered>")


def _csv_binding(path: String) -> String:
    try:
        _ = csv_binding_bytes(path, COMMA, True, False)
    except e:
        return String(e)
    return String("<answered>")


def _json_binding(path: String) -> String:
    try:
        _ = json_binding_bytes(path)
    except e:
        return String(e)
    return String("<answered>")


def test_a_store_url_is_refused_for_each_parquet_call() raises:
    var s = Session()
    var url = String("s3://b/k.parquet")
    var want = _parquet_text(url)
    assert_equal(_register_parquet(s, "t", url), want)
    assert_equal(_schema(url), want)
    assert_equal(_source(s, url, 0), want)


def test_a_url_is_refused_before_the_hive_mode() raises:
    var s = Session()
    var url = String("s3://b/k.parquet")
    # An unknown mode would be refused for itself on a local path.
    assert_equal(_source(s, url, 7), _parquet_text(url))
    assert_equal(_source(s, url, 1), _parquet_text(url))


def test_a_store_url_is_refused_for_csv_and_json() raises:
    var s = Session()
    var csv = String("s3://b/k.csv")
    var json = String("gs://b/k.jsonl")
    assert_equal(_register_csv(s, "c", csv), _not_read_text(csv, "CSV"))
    assert_equal(_csv_binding(csv), _not_read_text(csv, "CSV"))
    assert_equal(_register_json(s, "j", json), _not_read_text(json, "JSON"))
    assert_equal(_json_binding(json), _not_read_text(json, "JSON"))


def test_another_scheme_is_refused_for_the_store_it_names() raises:
    var s = Session()
    var url = String("https://example.com/k.parquet")
    var want = _no_store_text(url, "https")
    assert_equal(_register_parquet(s, "t", url), want)
    assert_equal(_schema(url), want)
    assert_equal(_source(s, url, 0), want)
    # The scheme is named in lower case, the URL as it was given.
    var upper = String("HTTPS://example.com/k.csv")
    assert_equal(_register_csv(s, "c", upper), _no_store_text(upper, "https"))
    assert_equal(_csv_binding(upper), _no_store_text(upper, "https"))
    var json = String("hdfs://nn/k.json")
    assert_equal(_register_json(s, "j", json), _no_store_text(json, "hdfs"))
    assert_equal(_json_binding(json), _no_store_text(json, "hdfs"))


def test_a_refused_url_registers_no_table() raises:
    var s = Session()
    assert_false(s.engine.catalog.has("t"))
    assert_equal(
        _register_parquet(s, "t", "s3://b/k.parquet"),
        _parquet_text("s3://b/k.parquet"),
    )
    assert_equal(
        _register_csv(s, "t", "s3://b/k.csv"), _not_read_text("s3://b/k.csv", "CSV")
    )
    assert_equal(
        _register_json(s, "t", "gs://b/k.jsonl"),
        _not_read_text("gs://b/k.jsonl", "JSON"),
    )
    assert_false(s.engine.catalog.has("t"))
    # The name is free: a local file registers under it.
    assert_equal(_register_parquet(s, "t", PARQUET), "<registered>")
    assert_true(s.engine.catalog.has("t"))
    # A path with `://` after a slash is a path: it is read, and not found.
    var odd = test_tmpdir() + "/dir/a://b.parquet"
    var refused = _register_parquet(s, "u", odd)
    assert_true(refused.find("STORAGE_URL_REFUSED").or_else(-1) < 0, refused)
    assert_false(s.engine.catalog.has("u"))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
