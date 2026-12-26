# =============================================================================
# app_entry/tests/test_env_reads.mojo — app_entry reads only the markers a
# place sets, through one file.
# =============================================================================
#
# The package's sources are staged beside this test as src/<file> (BUCK's
# test_data) and read as text:
#
#   * test_the_scan_saw_the_package: the staged files are exactly the
#     package's sources, so a new file is scanned or this test fails
#   * test_only_the_environment_source_reads_the_process: `_read_env` only in
#     environment.mojo; no getenv, setenv or external_call anywhere
#   * test_only_serve_and_run_read_the_process_environment: ProcessEnvironment
#     is built only in entry.mojo, once by serve's action and once by run's
#   * test_the_check_reads_only_the_three_markers: every `env.get(` names
#     AWS_LAMBDA_RUNTIME_API, K_SERVICE or CLOUD_RUN_JOB, each declared once
#     with its own name as its value
# =============================================================================

from std.os import listdir
from std.testing import TestSuite, assert_equal

comptime _FILES: List[String] = [
    "__init__.mojo",
    "entry.mojo",
    "environment.mojo",
    "places.mojo",
    "setting.mojo",
    "start_check.mojo",
]

comptime _MARKERS: List[String] = [
    "AWS_LAMBDA_RUNTIME_API",
    "CLOUD_RUN_JOB",
    "K_SERVICE",
]


def _read(name: String) raises -> String:
    with open(String("src/") + name, "r") as f:
        return f.read()


def _count(hay: String, needle: String) -> Int:
    var n = 0
    var at = hay.find(needle).or_else(-1)
    while at >= 0:
        n += 1
        at = hay.find(needle, at + needle.byte_length()).or_else(-1)
    return n


def test_the_scan_saw_the_package() raises:
    var seen = List[String]()
    for name in listdir("src"):
        seen.append(String(name))
    sort(seen)
    var files = materialize[_FILES]()
    assert_equal(len(seen), len(files))
    for i in range(len(files)):
        assert_equal(seen[i], files[i])
    assert_equal(_count(_read("environment.mojo"), "\ntrait EnvironmentSource:"), 1)


def test_only_the_environment_source_reads_the_process() raises:
    var files = materialize[_FILES]()
    for name in files:
        var text = _read(name)
        var reads = 2 if name == "environment.mojo" else 0
        assert_equal(_count(text, "_read_env"), reads, name)
        for banned in ["getenv", "setenv", "external_call", "os.environ"]:
            assert_equal(_count(text, banned), 0, name + ": " + banned)


def test_only_serve_and_run_read_the_process_environment() raises:
    var files = materialize[_FILES]()
    for name in files:
        var built = 2 if name == "entry.mojo" else 0
        assert_equal(_count(_read(name), "ProcessEnvironment()"), built, name)


def test_the_check_reads_only_the_three_markers() raises:
    var files = materialize[_FILES]()
    var markers = materialize[_MARKERS]()
    for name in files:
        var text = _read(name)
        var named = 0
        for m in markers:
            named += _count(text, String("env.get(") + m + ")")
        assert_equal(_count(text, "env.get("), named, name)
    var check = _read("start_check.mojo")
    for m in markers:
        var decl = String("\ncomptime ") + m + ': StaticString = "' + m + '"\n'
        assert_equal(_count(check, decl), 1, m)
        assert_equal(_count(check, String("env.get(") + m + ")") > 0, True, m)


def main() raises:
    var suite = TestSuite()
    suite.test[test_the_scan_saw_the_package]()
    suite.test[test_only_the_environment_source_reads_the_process]()
    suite.test[test_only_serve_and_run_read_the_process_environment]()
    suite.test[test_the_check_reads_only_the_three_markers]()
    suite^.run()
