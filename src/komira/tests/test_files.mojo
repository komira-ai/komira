"""komira.files: what a source holds, and the bytes it is bound as.

What it holds:
- an empty location and one holding a NUL byte are refused before any call,
  ARGUMENT_INVALID at stage SETUP, with no status;
- a URL (`<scheme>://`) is kept as written with its scheme in lower case, and a
  `://` with no scheme before it, or a scheme with a character a scheme cannot
  hold, is a local path;
- a relative path is made absolute against the working directory, `~` and a
  `~/` path against the home directory (a `~name` path is relative), and `.`, `..` and repeated slashes are removed,
  `..` stopping at the root;
- the WireBoundSource bytes decode to the `files` arm with the location, the
  ambient credential and nothing else.
"""

from std.os import getenv
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from komira import files
from komira._lib import working_directory
from komira.files import _absolute, _scheme_length
from komira_error import KomiraError, Stage
from plan_proto.bound_source import WireBoundSource
from proto_codec import decode_proto


def _refusal(location: String) -> KomiraError:
    try:
        _ = files(location)
    except e:
        return e^
    return KomiraError(Stage.RUNTIME, "files(" + location + ") was not refused")


def test_an_empty_location_is_refused() raises:
    var e = _refusal("")
    assert_true(e.stage == Stage.SETUP)
    assert_equal(e.code.value(), "ARGUMENT_INVALID")
    assert_equal(String(e), "location is empty")
    assert_false(Bool(e.status))
    assert_false(Bool(e.step))


def test_a_nul_byte_is_refused() raises:
    var e = _refusal("trips\0.parquet")
    assert_true(e.stage == Stage.SETUP)
    assert_equal(e.code.value(), "ARGUMENT_INVALID")
    assert_equal(String(e), "location holds a NUL byte")


def test_a_url_keeps_its_text_and_lowers_its_scheme() raises:
    assert_equal(files("s3://Bucket/Key.parquet").location(), "s3://Bucket/Key.parquet")
    assert_equal(files("HTTP://example.com/A.parquet").location(), "http://example.com/A.parquet")
    assert_equal(files("Abfss+x.y-z://c/d").location(), "abfss+x.y-z://c/d")
    assert_equal(String(files("gs://b/k")), "gs://b/k")


def test_a_path_that_only_looks_like_a_url_is_local() raises:
    var cwd = working_directory()
    assert_equal(files("://x").location(), cwd + "/:/x")
    assert_equal(files("1s3://x").location(), cwd + "/1s3:/x")
    assert_equal(files("s_3://x").location(), cwd + "/s_3:/x")
    assert_equal(files("s3:/x").location(), cwd + "/s3:/x")
    assert_equal(files("s3").location(), cwd + "/s3")
    assert_equal(files("s3:xy").location(), cwd + "/s3:xy")
    assert_equal(files("s3:/xy").location(), cwd + "/s3:/xy")
    assert_equal(_scheme_length(""), 0)


def test_a_relative_path_is_made_absolute() raises:
    var cwd = working_directory()
    assert_true(cwd.startswith("/"))
    assert_equal(files("trips.parquet").location(), cwd + "/trips.parquet")
    assert_equal(files("./data/../trips.parquet").location(), cwd + "/trips.parquet")


def test_a_home_path_is_expanded() raises:
    var home = getenv("HOME", "")
    assert_true(home.startswith("/"), "the test runner gives every test a HOME")
    assert_equal(files("~/trips.parquet").location(), _absolute(home + "/trips.parquet", "/"))
    assert_equal(files("~").location(), _absolute(home, "/"))
    assert_equal(files("~other/trips.parquet").location(), working_directory() + "/~other/trips.parquet")


def test_an_absolute_path_is_normalized() raises:
    assert_equal(files("/data//a/./b/../trips.parquet").location(), "/data/a/trips.parquet")
    assert_equal(files("/../../trips.parquet").location(), "/trips.parquet")
    assert_equal(files("/").location(), "/")
    assert_equal(files("/data/*.parquet").location(), "/data/*.parquet")


def test_absolute_joins_and_normalizes() raises:
    assert_equal(_absolute("a/b", "/w"), "/w/a/b")
    assert_equal(_absolute("../..", "/w/x"), "/")
    assert_equal(_absolute("/a/", "/w"), "/a")


def test_the_wire_bytes_are_the_files_arm() raises:
    var source = files("/data/trips.parquet")
    var decoded = decode_proto[WireBoundSource](source._wire())
    assert_equal(decoded._oneof0_case, 1)
    var f = decoded.files.value().copy()
    assert_equal(f.location, "/data/trips.parquet")
    assert_false(f.hive_partitioning)
    var access = f.access.value().copy()
    assert_equal(access.credential, "ambient")
    assert_equal(access.endpoint, "")
    assert_equal(access.region, "")
    assert_equal(access.addressing.number(), 0)
    assert_equal(access.signing_service, "")


def test_a_source_is_a_copyable_value() raises:
    var a = files("/data/trips.parquet")
    var b = a.copy()
    assert_equal(a.location(), b.location())


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
