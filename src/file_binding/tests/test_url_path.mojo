# =============================================================================
# url_path: telling a URL from a local path, and refusing a URL by name
# =============================================================================
#
# What each test proves:
#   * test_url_scheme_of_a_url_is_its_lower_cased_scheme: `s3://b`, `S3://b`,
#     `abfss://c/k` and a scheme with `+ . -` give the scheme in lower case.
#   * test_url_scheme_of_a_path_is_empty: an empty string, a first byte that is
#     not a letter, `://` after a slash, one slash only, a scheme with no
#     `//`, and a bare `://x` give the empty string.
#   * test_a_store_url_in_a_parquet_door_names_the_binding_spelling: the
#     refusal text for `s3://` and Parquet, by exact equality.
#   * test_a_store_url_in_another_format_says_it_is_not_read_yet: the text for
#     CSV, JSON and Avro on a store scheme, by exact equality.
#   * test_any_other_scheme_says_no_store_reads_it: the text for `https://` and
#     `FILE://`, with the scheme lower-cased and the URL as written.
#   * test_a_local_path_is_not_refused: a plain path, a relative path holding
#     `://` after a slash and an empty path return without raising.
# =============================================================================

from std.testing import TestSuite, assert_equal

from file_binding.url_path import refuse_url_path, url_scheme


def _refusal(path: String, format: String) raises -> String:
    var msg = String("")
    try:
        refuse_url_path(path, format)
    except e:
        msg = String(e)
    return msg^


def test_url_scheme_of_a_url_is_its_lower_cased_scheme() raises:
    assert_equal(url_scheme("s3://b"), "s3")
    assert_equal(url_scheme("S3://b"), "s3")
    assert_equal(url_scheme("abfss://c/k"), "abfss")
    assert_equal(url_scheme("a+b.c-d://x"), "a+b.c-d")


def test_url_scheme_of_a_path_is_empty() raises:
    assert_equal(url_scheme(""), "")
    assert_equal(url_scheme("3s://x"), "")
    assert_equal(url_scheme("dir/a://b"), "")
    assert_equal(url_scheme("s3:/b"), "")
    assert_equal(url_scheme("s3:"), "")
    assert_equal(url_scheme("://x"), "")


def test_a_store_url_in_a_parquet_door_names_the_binding_spelling() raises:
    assert_equal(
        _refusal("s3://b/k.parquet", "Parquet"),
        "STORAGE_URL_REFUSED: 's3://b/k.parquet' is a URL, and a local file"
        " path is read here; bind the objects to a name with add_sql_binding"
        " and a files source of this URL (komira.files in Python), then query"
        " the name",
    )


def test_a_store_url_in_another_format_says_it_is_not_read_yet() raises:
    assert_equal(
        _refusal("gs://b/k.csv", "CSV"),
        "STORAGE_URL_REFUSED: 'gs://b/k.csv' is a URL, and a local file path"
        " is read here; CSV objects are not read from an object store yet",
    )
    assert_equal(
        _refusal("az://c/k.json", "JSON"),
        "STORAGE_URL_REFUSED: 'az://c/k.json' is a URL, and a local file path"
        " is read here; JSON objects are not read from an object store yet",
    )
    assert_equal(
        _refusal("abfss://c/k.avro", "Avro"),
        "STORAGE_URL_REFUSED: 'abfss://c/k.avro' is a URL, and a local file"
        " path is read here; Avro objects are not read from an object store"
        " yet",
    )


def test_any_other_scheme_says_no_store_reads_it() raises:
    assert_equal(
        _refusal("https://example.com/k.parquet", "Parquet"),
        "STORAGE_URL_REFUSED: 'https://example.com/k.parquet' is a URL, and a"
        " local file path is read here; no store of this library reads"
        " 'https://' locations",
    )
    assert_equal(
        _refusal("FILE:///tmp/k.csv", "CSV"),
        "STORAGE_URL_REFUSED: 'FILE:///tmp/k.csv' is a URL, and a local file"
        " path is read here; no store of this library reads 'file://'"
        " locations",
    )


def test_a_local_path_is_not_refused() raises:
    assert_equal(_refusal("data/k.parquet", "Parquet"), "")
    assert_equal(_refusal("dir/a://b.parquet", "Parquet"), "")
    assert_equal(_refusal("", "Parquet"), "")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
