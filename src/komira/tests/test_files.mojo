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
  ambient credential and nothing else, and `files(location)` with no keyword
  sends the ambient credential and no setting;
- `credential=`, `endpoint=`, `region=` and `url_style=` go into the access:
  the credential's NAME, the settings as written and the addressing style
  (vhost 1, path 2), and no byte of a secret; the source writes its location
  only;
- a local path takes only `ambient()` and no setting; a credential of another
  store's kind than the scheme's, an empty or NUL-holding setting and a
  `url_style` other than the two are refused (ARGUMENT_INVALID at stage
  SETUP), the messages quoting no credential value; `anonymous()`, any
  credential on a scheme of no listed store, and each store's own kinds are
  accepted.
"""

from std.os import getenv
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from komira import Credential, Files, anonymous, aws_keys, aws_profile, azure_key, azure_sas, files, gcp_token
from komira._lib import working_directory
from komira.files import _absolute, _scheme_length
from komira_error import KomiraError, Stage
from plan_proto.bound_source import WireBoundSource, WireSourceAccess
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


def _access(source: Files) raises -> WireSourceAccess:
    return decode_proto[WireBoundSource](source._wire()).files.value().access.value().copy()


def test_files_with_no_keyword_binds_the_ambient_credential_and_no_setting() raises:
    var access = _access(files("/data/trips.parquet"))
    assert_equal(decode_proto[WireBoundSource](files("/data/trips.parquet")._wire()).files.value().location, "/data/trips.parquet")
    assert_equal(access.credential, "ambient")
    assert_equal(access.endpoint, "")
    assert_equal(access.region, "")
    assert_equal(access.addressing.number(), 0)
    assert_equal(access.signing_service, "")


def test_the_credential_name_and_settings_go_into_the_access_and_no_secret_does() raises:
    var keys = aws_keys("lake", key_id="AKIDSECRET", secret="TOPSECRET", session_token="TOKENSECRET")
    var source = files("S3://lake/t.parquet", credential=keys.copy(), endpoint="http://127.0.0.1:9", region="eu-1", url_style="path")
    var access = _access(source)
    assert_equal(access.credential, "lake")
    assert_equal(access.endpoint, "http://127.0.0.1:9")
    assert_equal(access.region, "eu-1")
    assert_equal(access.addressing.number(), 2)
    assert_equal(access.signing_service, "")
    assert_equal(source.location(), "s3://lake/t.parquet")
    var wire = String(from_utf8_lossy=Span(source._wire()))
    for secret in ["AKIDSECRET", "TOPSECRET", "TOKENSECRET"]:
        assert_false(secret in wire)
    assert_equal(String(source), "s3://lake/t.parquet")
    assert_equal(_access(files("s3://lake/t.parquet", url_style="vhost")).addressing.number(), 1)
    assert_equal(_access(files("s3://lake/t.parquet", credential=anonymous())).credential, "anonymous")
    assert_equal(_access(files("s3://lake/t.parquet")).credential, "ambient")


def _refusal_of(which: Int) -> KomiraError:
    """The refusal of each case: a local path with a credential, with an
    endpoint, a region and a url_style; an AWS credential on gs://, a GCP one
    on s3://, an Azure one on s3://; an empty endpoint, a region with a NUL
    byte, a url_style of neither value; a local path with anonymous(); an
    AWS profile on gs:// and on a local path."""
    try:
        var keys = aws_keys("lake", key_id="AKIDSECRET", secret="TOPSECRET")
        if which == 0:
            _ = files("/data/t.parquet", credential=keys.copy())
        elif which == 1:
            _ = files("/data/t.parquet", endpoint="http://127.0.0.1:9")
        elif which == 2:
            _ = files("/data/t.parquet", region="eu-1")
        elif which == 3:
            _ = files("/data/t.parquet", url_style="path")
        elif which == 4:
            _ = files("gs://b/t.parquet", credential=keys.copy())
        elif which == 5:
            _ = files("s3://b/t.parquet", credential=gcp_token("g", token="TOKENSECRET"))
        elif which == 6:
            _ = files("s3a://b/t.parquet", credential=azure_key("a", account="acct", key="KEYSECRET"))
        elif which == 7:
            _ = files("s3://b/t.parquet", endpoint="")
        elif which == 8:
            _ = files("s3://b/t.parquet", region="eu\0-1")
        elif which == 9:
            _ = files("s3://b/t.parquet", url_style="Path")
        elif which == 10:
            _ = files("/data/t.parquet", credential=anonymous())
        elif which == 11:
            _ = files("gs://b/t.parquet", credential=aws_profile("p", profile="etl"))
        else:
            _ = files("/data/t.parquet", credential=aws_profile("p", profile="etl"))
    except e:
        return e^
    return KomiraError(Stage.RUNTIME, "files was not refused")


def test_a_credential_or_setting_that_does_not_fit_the_source_is_refused() raises:
    var local = "a local path is read under the process's own identity: credential= takes only ambient(), not "
    var expected: List[String] = [
        local + "AwsKeys",
        "a local path takes no endpoint=, region= or url_style=",
        "a local path takes no endpoint=, region= or url_style=",
        "a local path takes no endpoint=, region= or url_style=",
        "credential= is AwsKeys, which does not read gs:// locations",
        "credential= is GcpToken, which does not read s3:// locations",
        "credential= is AzureKey, which does not read s3a:// locations",
        "endpoint= is empty",
        "region= holds a NUL byte",
        "url_style= must be 'vhost' or 'path', not 'Path'",
        local + "anonymous",
        "credential= is AwsProfile, which does not read gs:// locations",
        local + "AwsProfile",
    ]
    for which in range(len(expected)):
        var e = _refusal_of(which)
        assert_true(e.stage == Stage.SETUP)
        assert_equal(e.code.value(), "ARGUMENT_INVALID")
        assert_equal(String(e), expected[which])
        assert_false(Bool(e.status))


def _accepted(location: String, var credential: Credential, expected_location: String, expected_name: String) raises:
    """`files(location, credential=credential)` is accepted, keeps the location
    and binds the credential by its name alone."""
    var source = files(location, credential=credential^)
    assert_equal(source.location(), expected_location)
    var bound = decode_proto[WireBoundSource](source._wire())
    assert_equal(bound.files.value().location, expected_location)
    var access = bound.files.value().access.value().copy()
    assert_equal(access.credential, expected_name)
    assert_equal(access.endpoint, "")
    assert_equal(access.region, "")
    assert_equal(access.addressing.number(), 0)


def test_each_stores_own_credentials_and_unlisted_schemes_are_accepted() raises:
    _accepted("s3://b/t", aws_keys("a", key_id="k", secret="s"), "s3://b/t", "a")
    _accepted("s3://b/t", aws_profile("p", profile="etl"), "s3://b/t", "p")
    _accepted("S3A://b/t", aws_profile("p", profile="etl"), "s3a://b/t", "p")
    _accepted("GCS://b/t", gcp_token("g", token="t"), "gcs://b/t", "g")
    _accepted("az://c/t", azure_key("z", account="acct", key="k"), "az://c/t", "z")
    _accepted("abfss://c/t", azure_sas("s", account="acct", sas="t"), "abfss://c/t", "s")
    _accepted("gs://b/t", anonymous(), "gs://b/t", "anonymous")
    # A scheme no store of the package lists is left to the library, which
    # refuses it when the source is bound: files() keeps it as written.
    _accepted("https://example.com/t.parquet", aws_keys("a", key_id="k", secret="s"), "https://example.com/t.parquet", "a")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
