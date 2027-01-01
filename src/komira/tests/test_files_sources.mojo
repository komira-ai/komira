"""A `files` source read by the frames, against libkomira itself: a Parquet
frame binds the source on its own session and reads it through the bound
path; CSV and JSON frames read a local `files` value as a path and refuse a
URL one.

Each test writes its input under the test's scratch directory, as a user's
program can, and compares the rows with those of the same frame over the
plain path. No test reaches a network: every remote source here is refused
before a store is dialled.

What it holds:
- scan_parquet over `files` of a local file, of a glob and of a directory
  collects the rows of scan_parquet over the same path, and a sink writes the
  same file from either;
- the source a session binds for a `files` value is the library's local
  Parquet source of the path (absolute paths, local, no bound name), and each
  frame source of a session is named `#frame-source-<n>` in turn;
- scan_csv and scan_ndjson over `files` of a local file read the rows of the
  path read;
- scan_csv and scan_ndjson over `files` of an `s3://` URL are refused before
  the library is called, BIND_SOURCE_UNSUPPORTED at stage SETUP, with the
  message that says the engine has no reader of CSV or JSON objects in an
  object store yet; over `files` of an `https://` URL they are refused as
  STORAGE_URL_REFUSED, naming the https source that is not built, and over a
  scheme no store reads as STORAGE_URL_REFUSED, naming the scheme;
- an S3 source with a credential and no region is refused by the library when
  the frame is run (STORAGE_REGION_UNKNOWN), and an `https://` source is
  refused as STORAGE_URL_REFUSED, neither message holding a key id or a
  secret; a source whose name nothing bound is BIND_NAME_UNBOUND;
- a `gs://` source with a token and an `http://` endpoint is refused by the
  library before any dial (STORAGE_URL_REFUSED: Cloud Storage is read over
  TLS only), word for word, the message holding no token.

The reads of object-store sources over a store are
src/tests/e2e/komira_objectstore_e2e's, against loopback fakes.
"""

from std.os import getenv, makedirs
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from komira import LazyFrame, anonymous, aws_keys, files, gcp_token, scan_csv, scan_ndjson, scan_parquet
from komira._lib import bind_source, bound_source
from komira._session import Session
from komira_error import KomiraError, Stage
from plan_proto.plan import WireParquetSource
from proto_codec import decode_proto


def _scratch(name: String) raises -> String:
    var d = getenv("TEST_TMPDIR", "")
    if d == "":
        raise Error("TEST_TMPDIR is not set; the test runner sets it")
    var dir = d + "/" + name
    makedirs(dir, exist_ok=True)
    return dir


def _write(path: String, text: String) raises -> String:
    with open(path, "w") as f:
        f.write(text)
    return path


comptime _CSV = "city,fare,n\nParis,8.5,1\nLyon,12.0,2\nLyon,30.25,\n"
comptime _NDJSON = (
    '{"city":"Paris","fare":8.5,"n":1}\n{"city":"Lyon","fare":12.0,"n":2}\n{"city":"Lyon","fare":30.25,"n":null}\n'
)


def _table(frame: LazyFrame) raises -> String:
    return String(frame.sort("fare").collect())


def _parquet(name: String) raises -> String:
    """A Parquet file of the trips in a directory of its own, whose path is
    answered."""
    var dir = _scratch(name)
    var out = dir + "/trips.parquet"
    scan_csv(_write(dir + "/trips.csv", _CSV)).sink_parquet(out)
    return out


def test_a_local_files_source_reads_the_rows_of_the_path() raises:
    var path = _parquet("files_local")
    var expected = _table(scan_parquet(path))
    assert_true("Paris" in expected)
    assert_equal(_table(scan_parquet(files(path))), expected)
    var dir = String(path[byte = : path.rfind("/").or_else(-1)])
    assert_equal(_table(scan_parquet(files(dir + "/*.parquet"))), expected)
    assert_equal(_table(scan_parquet(files(dir))), expected)
    makedirs(dir + "/copy", exist_ok=True)
    var out = dir + "/copy/again.parquet"
    scan_parquet(files(path)).sink_parquet(out)
    assert_equal(_table(scan_parquet(out)), expected)


def test_a_session_binds_the_local_source_of_a_files_value() raises:
    var path = _parquet("files_bound")
    var session = Session()
    assert_equal(session._next_source_name(), "#frame-source-1")
    assert_equal(session._next_source_name(), "#frame-source-2")
    bind_source(session._lib, session._ctx, "#frame-source-3", files(path)._wire())
    var src = decode_proto[WireParquetSource](bound_source(session._lib, session._ctx, "#frame-source-3"))
    assert_equal(len(src.paths), 1)
    assert_equal(src.paths[0], path)
    assert_true(src.fs_is_local)
    assert_false(Bool(src.bound_source))
    var other = Session()
    assert_equal(other._next_source_name(), "#frame-source-1")


def _unbound_refusal() -> KomiraError:
    try:
        var session = Session()
        _ = bound_source(session._lib, session._ctx, "#frame-source-9")
    except e:
        return e^
    return KomiraError(Stage.RUNTIME, "an unbound name was answered")


def test_a_name_nothing_bound_is_refused() raises:
    var e = _unbound_refusal()
    assert_true(e.stage == Stage.BIND)
    assert_equal(e.code.value(), "BIND_NAME_UNBOUND")
    assert_true(String(e).startswith("BIND_NAME_UNBOUND: "), String(e))


def test_a_local_files_source_reads_csv_and_ndjson_as_a_path() raises:
    var csv = _write(_scratch("files_csv") + "/trips.csv", _CSV)
    var expected = _table(scan_csv(csv))
    assert_equal(_table(scan_csv(files(csv))), expected)
    var ndjson = _write(_scratch("files_ndjson") + "/trips.ndjson", _NDJSON)
    assert_equal(_table(scan_ndjson(files(ndjson))), _table(scan_ndjson(ndjson)))
    var semi = _write(_scratch("files_csv_semi") + "/t.csv", "Paris;1\nLyon;2\n")
    assert_equal(scan_csv(files(semi), separator=";", has_header=False).collect().num_rows(), 2)


def _text_refusal(location: String, csv: Bool) -> KomiraError:
    try:
        if csv:
            _ = scan_csv(files(location, credential=anonymous()))
        else:
            _ = scan_ndjson(files(location, credential=anonymous()))
    except e:
        return e^
    return KomiraError(Stage.RUNTIME, "the reader was not refused")


def _object_refusal(csv: Bool) -> KomiraError:
    try:
        if csv:
            _ = scan_csv(files("s3://lake/trips.csv", credential=aws_keys("lake", key_id="AKIDSECRET", secret="TOPSECRET")))
        else:
            _ = scan_ndjson(files("s3://lake/trips.ndjson"))
    except e:
        return e^
    return KomiraError(Stage.RUNTIME, "the reader was not refused")


def _object_message(reader: String, kind: String) -> String:
    return (
        "BIND_SOURCE_UNSUPPORTED: " + reader + " was given a files source of 's3://', and the engine does not read "
        + kind + " objects from an object store yet: that needs an object-store reader of CSV and JSON objects,"
        " which is not built. Parquet objects of an object store are read by scan_parquet, and a local "
        + kind + " file by a files source of its path"
    )


def _url_message(reader: String, kind: String, scheme: String, missing: String) -> String:
    return (
        "STORAGE_URL_REFUSED: " + reader + " was given a files source of '" + scheme + "://', which this library"
        " does not read: " + missing + ". A local " + kind + " file is read by a files source of its path"
    )


def test_csv_and_ndjson_refuse_an_object_store_source_before_the_library() raises:
    var e = _object_refusal(True)
    assert_true(e.stage == Stage.SETUP)
    assert_equal(e.code.value(), "BIND_SOURCE_UNSUPPORTED")
    assert_equal(String(e), _object_message("scan_csv", "CSV"))
    assert_false(Bool(e.status))
    e = _object_refusal(False)
    assert_true(e.stage == Stage.SETUP)
    assert_equal(e.code.value(), "BIND_SOURCE_UNSUPPORTED")
    assert_equal(String(e), _object_message("scan_ndjson", "JSON"))


def test_csv_and_ndjson_refuse_an_https_source_as_a_url_no_store_reads() raises:
    var missing = String("an https:// source, with its credential rules, is not built (komira-ai/komira#2345)")
    var e = _text_refusal("https://example.com/trips.csv", True)
    assert_true(e.stage == Stage.SETUP)
    assert_equal(e.code.value(), "STORAGE_URL_REFUSED")
    assert_equal(String(e), _url_message("scan_csv", "CSV", "https", missing))
    assert_false(Bool(e.status))
    e = _text_refusal("https://example.com/trips.ndjson", False)
    assert_equal(e.code.value(), "STORAGE_URL_REFUSED")
    assert_equal(String(e), _url_message("scan_ndjson", "JSON", "https", missing))


def test_csv_and_ndjson_refuse_a_scheme_no_store_reads() raises:
    var missing = String("no store of this library reads 'ftp://' locations")
    var e = _text_refusal("ftp://example.com/trips.csv", True)
    assert_equal(e.code.value(), "STORAGE_URL_REFUSED")
    assert_equal(String(e), _url_message("scan_csv", "CSV", "ftp", missing))
    e = _text_refusal("ftp://example.com/trips.ndjson", False)
    assert_equal(String(e), _url_message("scan_ndjson", "JSON", "ftp", missing))


def _collect_refusal(source: String, secret_free: Bool) -> KomiraError:
    try:
        if secret_free:
            _ = scan_parquet(files(source, credential=anonymous())).collect()
        else:
            _ = scan_parquet(files(source, credential=aws_keys("lake", key_id="AKIDSECRET", secret="TOPSECRET"))).collect()
    except e:
        return e^
    return KomiraError(Stage.RUNTIME, "the frame was not refused")


def test_an_s3_source_with_no_region_is_refused_by_the_library_without_the_keys() raises:
    var e = _collect_refusal("s3://lake/trips.parquet", False)
    assert_true(e.stage == Stage.BIND)
    assert_equal(e.code.value(), "STORAGE_REGION_UNKNOWN")
    assert_equal(
        String(e),
        "STORAGE_REGION_UNKNOWN: add_sql_binding name=#frame-source-1: s3://lake/trips.parquet names no region;"
        " give the source its region",
    )
    assert_false("AKIDSECRET" in String(e))
    assert_false("TOPSECRET" in String(e))


def test_an_https_source_is_refused_by_the_library() raises:
    var e = _collect_refusal("https://example.com/trips.parquet", True)
    assert_equal(e.code.value(), "STORAGE_URL_REFUSED")
    assert_true(String(e).startswith("STORAGE_URL_REFUSED: "))


def _gcs_plaintext_refusal() -> KomiraError:
    try:
        var token = gcp_token("lake", token="ya29.TOKENSECRET")
        _ = scan_parquet(files("gs://lake/trips.parquet", credential=token^, endpoint="http://127.0.0.1:9")).collect()
    except e:
        return e^
    return KomiraError(Stage.RUNTIME, "the frame was not refused")


def test_a_gs_source_with_a_plaintext_endpoint_is_refused_before_any_dial() raises:
    var e = _gcs_plaintext_refusal()
    assert_true(e.stage == Stage.BIND)
    assert_equal(e.code.value(), "STORAGE_URL_REFUSED")
    assert_equal(
        String(e),
        "STORAGE_URL_REFUSED: add_sql_binding name=#frame-source-1: a gs:// endpoint must start with https://:"
        " Cloud Storage is read over gRPC on TLS, with no plaintext route",
    )
    assert_false("TOKENSECRET" in String(e))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
