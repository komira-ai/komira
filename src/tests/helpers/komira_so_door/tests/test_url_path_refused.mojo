# =============================================================================
# A URL given where libkomira reads a local file path: refused by name
# =============================================================================
#
# komira_register_parquet, komira_register_csv, komira_register_json,
# komira_parquet_schema, komira_parquet_source, komira_csv_binding and
# komira_json_binding each take a local file path. A path that starts with a
# scheme is refused first, before the name, the mode or the file is looked at,
# with STORAGE_URL_REFUSED and a text that says what reads such a location
# instead. Each case runs on a session of the published libkomira (SoSession),
# and the text compared is komira_last_error's.
#
# What each test proves, through libkomira:
#   * test_a_store_url_is_refused_for_each_parquet_call: an s3:// Parquet
#     location is refused by komira_register_parquet, komira_parquet_schema
#     and komira_parquet_source with the text that points at add_sql_binding.
#   * test_a_url_is_refused_before_the_hive_mode: komira_parquet_source with an
#     unknown hive mode and a URL is the URL's refusal; a valid mode gives the
#     same text.
#   * test_a_store_url_is_refused_for_csv_and_json: an s3:// CSV and a gs://
#     JSON location are refused by the register and binding calls with the
#     text that says those objects are not read from a store yet.
#   * test_another_scheme_is_refused_for_the_store_it_names: an https://
#     location, and a scheme in upper case, are refused as a scheme no store
#     reads, naming the scheme in lower case.
#   * test_a_refused_url_registers_no_table: after each register call refused,
#     the name is free (a query of it is refused at bind as an unknown table,
#     and a local file registers under it, after which the query answers); a
#     path with `://` after a slash is a path, not a URL, and registers
#     nothing either.
#
# The code and step a caller of the C surface reads (STORAGE_URL_REFUSED, bind)
# are held end to end by python/tests/run/test_url_refused.py.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from komira_so_session import SoSession
from runtime_paths import test_tmpdir

comptime PARQUET = "two_columns.parquet"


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


def _unknown_table_text(name: String) -> String:
    return "bind: SQL bind error: unknown table '" + name + "'"


def _register_parquet(mut s: SoSession, name: String, path: String) raises -> String:
    return s.register_parquet_refusal(name, path).message.copy()


def _register_csv(mut s: SoSession, name: String, path: String) raises -> String:
    return s.register_csv_refusal(name, path).message.copy()


def _register_json(mut s: SoSession, name: String, path: String) raises -> String:
    return s.register_json_refusal(name, path).message.copy()


def _schema(mut s: SoSession, path: String) raises -> String:
    return s.parquet_schema_refusal(path).message.copy()


def _source(mut s: SoSession, path: String, mode: Int32) raises -> String:
    return s.door.parquet_source_refusal(path, mode).message.copy()


def _csv_binding(mut s: SoSession, path: String) raises -> String:
    return s.csv_binding_refusal(path).message.copy()


def _json_binding(mut s: SoSession, path: String) raises -> String:
    return s.json_binding_refusal(path).message.copy()


def _query_of_name(mut s: SoSession, name: String) raises -> String:
    """The text of the refusal of a query of table `name`; raises when the
    query answers, that is when the name is registered."""
    return s.sql_refusal("SELECT * FROM " + name).message.copy()


def test_a_store_url_is_refused_for_each_parquet_call() raises:
    var s = SoSession.open()
    var url = String("s3://b/k.parquet")
    var want = _parquet_text(url)
    assert_equal(_register_parquet(s, "t", url), want)
    assert_equal(_schema(s, url), want)
    assert_equal(_source(s, url, 0), want)


def test_a_url_is_refused_before_the_hive_mode() raises:
    var s = SoSession.open()
    var url = String("s3://b/k.parquet")
    # An unknown mode would be refused for itself on a local path.
    assert_equal(_source(s, url, 7), _parquet_text(url))
    assert_equal(_source(s, url, 1), _parquet_text(url))


def test_a_store_url_is_refused_for_csv_and_json() raises:
    var s = SoSession.open()
    var csv = String("s3://b/k.csv")
    var json = String("gs://b/k.jsonl")
    assert_equal(_register_csv(s, "c", csv), _not_read_text(csv, "CSV"))
    assert_equal(_csv_binding(s, csv), _not_read_text(csv, "CSV"))
    assert_equal(_register_json(s, "j", json), _not_read_text(json, "JSON"))
    assert_equal(_json_binding(s, json), _not_read_text(json, "JSON"))


def test_another_scheme_is_refused_for_the_store_it_names() raises:
    var s = SoSession.open()
    var url = String("https://example.com/k.parquet")
    var want = _no_store_text(url, "https")
    assert_equal(_register_parquet(s, "t", url), want)
    assert_equal(_schema(s, url), want)
    assert_equal(_source(s, url, 0), want)
    # The scheme is named in lower case, the URL as it was given.
    var upper = String("HTTPS://example.com/k.csv")
    assert_equal(_register_csv(s, "c", upper), _no_store_text(upper, "https"))
    assert_equal(_csv_binding(s, upper), _no_store_text(upper, "https"))
    var json = String("hdfs://nn/k.json")
    assert_equal(_register_json(s, "j", json), _no_store_text(json, "hdfs"))
    assert_equal(_json_binding(s, json), _no_store_text(json, "hdfs"))


def test_a_refused_url_registers_no_table() raises:
    var s = SoSession.open()
    # The session held nothing before: the name is not a table.
    assert_equal(_query_of_name(s, "t"), _unknown_table_text("t"))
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
    assert_equal(_query_of_name(s, "t"), _unknown_table_text("t"))
    # The name is free: a local file registers under it.
    s.register_parquet("t", PARQUET)
    var rows = s.sql("SELECT * FROM t")
    assert_equal(rows.num_columns(), 2)
    assert_equal(rows.schema().field_name(0), "i64")
    assert_equal(rows.schema().field_name(1), "s")
    # A path with `://` after a slash is a path: it is read, and not found.
    var odd = test_tmpdir() + "/dir/a://b.parquet"
    var refused = _register_parquet(s, "u", odd)
    assert_true(refused.find("STORAGE_URL_REFUSED").or_else(-1) < 0, refused)
    assert_equal(_query_of_name(s, "u"), _unknown_table_text("u"))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
