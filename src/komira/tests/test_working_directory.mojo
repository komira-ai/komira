"""komira.files with no working directory and with no HOME: a relative location
cannot be made absolute, and a `~` one cannot be expanded; each is refused
(ARGUMENT_INVALID at SETUP). An absolute one still is a source.

The test enters a scratch directory and removes it, which getcwd(3) then
refuses on Linux and macOS. It is a file of its own because the working
directory and the environment belong to the whole process.
"""

# FFI-BOUNDARY: chdir(2) and rmdir(2), called by this test only. Each path is a
# List[UInt8] this frame owns, NUL-terminated, borrowed for the one call; the C
# library keeps no pointer and allocates nothing.

from std.ffi import external_call
from std.os import getenv, makedirs, unsetenv
from std.testing import TestSuite, assert_equal, assert_true

from komira import files
from komira_error import KomiraError, Stage


def _c_path(path: String) -> List[UInt8]:
    var out = List[UInt8]()
    for b in path.as_bytes():
        out.append(b)
    out.append(0)
    return out^


def _call(name: StaticString, path: String) raises:
    var p = _c_path(path)
    var rc: Int32
    if name == "chdir":
        # SAFETY: `p` is NUL-terminated, owned by this frame, read below.
        rc = external_call["chdir", Int32](p.unsafe_ptr())
    else:
        # SAFETY: as above.
        rc = external_call["rmdir", Int32](p.unsafe_ptr())
    _ = len(p)
    if rc != 0:
        raise Error(String(name) + " " + path + " failed")


def test_a_relative_location_needs_a_working_directory() raises:
    var d = getenv("TEST_TMPDIR", "")
    if d == "":
        raise Error("TEST_TMPDIR is not set; the test runner sets it")
    var gone = d + "/gone"
    makedirs(gone, exist_ok=True)
    _call("chdir", gone)
    _call("rmdir", gone)
    var text = String("")
    var code = String("")
    var stage = Stage.RUNTIME
    try:
        _ = files("trips.parquet")
    except e:
        text = String(e)
        code = e.code.value()
        stage = e.stage
    assert_equal(text, "the working directory could not be read, so a relative location cannot be made absolute")
    assert_equal(code, "ARGUMENT_INVALID")
    assert_true(stage == Stage.SETUP)
    assert_equal(files("/data/trips.parquet").location(), "/data/trips.parquet")


def test_a_home_location_needs_home() raises:
    _ = unsetenv("HOME")
    var text = String("")
    var code = String("")
    try:
        _ = files("~/trips.parquet")
    except e:
        text = String(e)
        code = e.code.value()
    assert_equal(text, "HOME is not set, so ~/trips.parquet cannot be expanded")
    assert_equal(code, "ARGUMENT_INVALID")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
