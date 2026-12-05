# =============================================================================
# test_unresolved_report_cli.mojo -- run_unresolved_report, the command line
#   of the unresolved_report program, over a sample written to the test's
#   scratch directory.
# =============================================================================
#
#   writes      the files `files.txt` names (empty lines skipped) are read
#               from `--dir`, indexed as one set under `--prefix`, and
#               `--out` receives exactly zig_unresolved_report's table of
#               that set, the flags in any order.
#   refusals    a missing flag, a flag with no value after it, a missing
#               `files.txt`, a listed file that is missing, and a file the
#               indexer refuses each raise an error naming it.
# =============================================================================

from std.os import makedirs
from std.testing import TestSuite, assert_equal, assert_raises

from runtime_paths import test_tmpdir

from scip_zig import (
    SCIP_ZIG_SYNTAX,
    ZigSource,
    run_unresolved_report,
    zig_index_files,
    zig_unresolved_report,
)

comptime _MAIN: String = 'const lib = @import("lib.zig");\npub fn main() void {\n    lib.say();\n    lib.gone();\n}\n'
comptime _LIB: String = "pub fn say() void {}\n"


def _write(path: String, text: String) raises:
    with open(path, "w") as f:
        f.write(text)


def _read(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


def _sample(name: String, listing: String) raises -> String:
    """A sample directory `name` in the scratch directory holding `src/main.zig`
    and `src/lib.zig`, with `listing` as its files.txt."""
    var dir = test_tmpdir() + "/" + name
    makedirs(dir + "/src", exist_ok=True)
    _write(dir + "/src/main.zig", _MAIN)
    _write(dir + "/src/lib.zig", _LIB)
    _write(dir + "/files.txt", listing)
    return dir^


def _args(dir: String, dest: String) -> List[String]:
    return ["--dir", dir, "--prefix", "cli/", "--out", dest]


def test_writes_the_table_of_the_listed_files() raises:
    var dir = _sample("listed", "src/main.zig\n\nsrc/lib.zig\n")
    var out = test_tmpdir() + "/listed.tsv"
    run_unresolved_report(_args(dir, out))
    var sources = List[ZigSource]()
    sources.append(ZigSource("cli/src/main.zig", _MAIN))
    sources.append(ZigSource("cli/src/lib.zig", _LIB))
    var want = zig_unresolved_report(zig_index_files(sources))
    assert_equal(_read(out), want)
    # `lib` (twice) and `say` resolve, `say` into the other file; `gone`,
    # which lib.zig lacks, is undeclared.
    assert_equal(
        want,
        "file\treferences\tresolved\tunresolved\tunresolved share\tcomptime\tvalue\tinferred\texternal\tundeclared\n"
        + "cli/src/main.zig\t4\t3\t1\t25.0%\t0\t0\t0\t0\t1\n"
        + "cli/src/lib.zig\t0\t0\t0\t-\t0\t0\t0\t0\t0\n"
        + "total\t4\t3\t1\t25.0%\t0\t0\t0\t0\t1\n",
    )


def test_flags_in_any_order() raises:
    var dir = _sample("order", "src/lib.zig")
    var out = test_tmpdir() + "/order.tsv"
    run_unresolved_report(["--out", out, "--prefix", "", "--dir", dir])
    assert_equal(
        _read(out),
        "file\treferences\tresolved\tunresolved\tunresolved share\tcomptime\tvalue\tinferred\texternal\tundeclared\n"
        + "src/lib.zig\t0\t0\t0\t-\t0\t0\t0\t0\t0\n"
        + "total\t0\t0\t0\t-\t0\t0\t0\t0\t0\n",
    )


def test_a_missing_flag_is_named() raises:
    var dir = _sample("flags", "src/lib.zig\n")
    var out = test_tmpdir() + "/flags.tsv"
    with assert_raises(contains="unresolved_report: missing --dir <value>"):
        run_unresolved_report(["--prefix", "", "--out", out])
    with assert_raises(contains="unresolved_report: missing --prefix <value>"):
        run_unresolved_report(["--dir", dir, "--out", out])
    # A flag with nothing after it has no value.
    with assert_raises(contains="unresolved_report: missing --out <value>"):
        run_unresolved_report(["--dir", dir, "--prefix", "", "--out"])


def test_a_file_it_cannot_read_is_named() raises:
    var dir = _sample("missing", "src/main.zig\nsrc/nope.zig\n")
    var out = test_tmpdir() + "/missing.tsv"
    with assert_raises(contains="unresolved_report: cannot read " + dir + "/src/nope.zig: "):
        run_unresolved_report(_args(dir, out))
    var empty = test_tmpdir() + "/no_listing"
    makedirs(empty, exist_ok=True)
    with assert_raises(contains="unresolved_report: cannot read " + empty + "/files.txt: "):
        run_unresolved_report(_args(empty, out))


def test_a_refused_file_is_named() raises:
    var dir = _sample("refused", "src/bad.zig\n")
    _write(dir + "/src/bad.zig", "const S = struct {")
    with assert_raises(contains=SCIP_ZIG_SYNTAX + ": line 1 column 18: `{` is never closed (in cli/src/bad.zig)"):
        run_unresolved_report(_args(dir, test_tmpdir() + "/refused.tsv"))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
