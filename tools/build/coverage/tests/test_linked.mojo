from std.os import getenv, makedirs
from std.testing import assert_equal, assert_true

from covcheck.analyze import FORMAT_COBERTURA, Input, Sources
from covcheck.cli import EXIT_INPUT, EXIT_OK, EXIT_USAGE, run
from covcheck.linked import LinkedCensus, LinkedPackage, LinkedRuns, linked_census, linked_json, linked_summary, parse_linked_runs
from covcheck.paths import RepoFiles, repo_files_of
from covcheck.text import read_text, write_text

# `covcheck linked`: what the tests that load a shared library ran, per
# package that owns the source. The repository is a shared library
# (src/so/abi.mojo) over two libraries: src/low, whose own tests ran some of
# its lines, and src/top; src/loader holds the test that loads it.

comptime LOW = '<class filename="src/low/low.mojo"><lines>'
comptime ABI = '<class filename="src/so/abi.mojo"><lines><line number="1" hits="4"/></lines></class>'
comptime TEST = '<class filename="src/loader/tests/test_load.mojo"><lines><line number="1" hits="1"/></lines></class>'


def _files() -> List[String]:
    var l = List[String]()
    l.append("BUCK")
    l.append("src/loader/BUCK")
    l.append("src/loader/tests/test_load.mojo")
    l.append("src/low/BUCK")
    l.append("src/low/low.mojo")
    l.append("src/so/BUCK")
    l.append("src/so/abi.mojo")
    l.append("src/top/BUCK")
    l.append("src/top/top.mojo")
    return l^


def _sources() -> Sources:
    var s = Sources(String(""))
    s.texts[String("src/loader/tests/test_load.mojo")] = String("a\n")
    s.texts[String("src/low/low.mojo")] = String("a\nb\nc\nd\n")
    s.texts[String("src/so/abi.mojo")] = String("a\n")
    s.texts[String("src/top/top.mojo")] = String("a\n")
    return s^


def _xml(classes: String) -> String:
    return String("<coverage><packages><package><classes>") + classes + String("</classes></package></packages></coverage>")


def _low(lines: String) -> String:
    return String(LOW) + lines + String("</lines></class>")


def _linked_xml() -> String:
    """The test ran lines 2 and 3 of low.mojo, and not 1 and 4."""
    return _xml(
        String(TEST) + String(ABI)
        + _low(String('<line number="1" hits="0"/><line number="2" hits="1"/><line number="3" hits="7"/><line number="4" hits="0"/>'))
    )


def _own_xml() -> String:
    """low's own test ran lines 1 and 2."""
    return _xml(_low(String('<line number="1" hits="1"/><line number="2" hits="1"/><line number="3" hits="0"/><line number="4" hits="0"/>')))


def _runs(extra: String = "") raises -> LinkedRuns:
    return parse_linked_runs(
        String("library\t//src/so:so\nmain\tsrc/so/abi.mojo\nowner\tsrc/low\nowner\tsrc/top\nlinked\t//src/loader:loader test_load\tl.xml\n") + extra,
        String("runs"),
    )


def _one(origin: String, text: String) -> List[Input]:
    var l = List[Input]()
    l.append(Input(String(FORMAT_COBERTURA), String(""), origin, text))
    return l^


def test_a_dependencys_lines_count_for_the_dependency() raises:
    """Lines 2 and 3 of low.mojo ran through the shared library; line 3 ran
    in no test of src/low. The loading test's package has no row."""
    var runs = _runs(String("own\t//src/low:low\to.xml\n"))
    var c = linked_census(runs, _one(String("l.xml"), _linked_xml()), _one(String("o.xml"), _own_xml()), repo_files_of(_files()), _sources())
    assert_equal(len(c.packages), 2)
    ref low = c.packages[0]
    assert_equal(low.package, "src/low")
    assert_equal(low.found, 4)
    assert_equal(low.own_hit, 2)
    assert_equal(low.linked_hit, 2)
    assert_equal(low.linked_only, 1)
    assert_equal(low.hit, 3)
    ref so = c.packages[1]
    assert_equal(so.package, "src/so")
    assert_equal(so.found, 1)
    assert_equal(so.own_hit, -1)
    assert_equal(so.linked_hit, 1)
    assert_equal(len(c.not_loaded), 0)
    # src/top is compiled in and no report names it.
    assert_equal(len(c.no_record), 1)
    assert_equal(c.no_record[0], "src/top")


def test_a_file_no_report_names_counts_unrun() raises:
    """A second source of src/low that neither side compiled is executable
    and unrun, as `covcheck report` counts it."""
    var files = _files()
    files.append(String("src/low/more.mojo"))
    var src = _sources()
    src.texts[String("src/low/more.mojo")] = String("def more() -> Int:\n    return 1\n")
    var runs = _runs()
    var c = linked_census(runs, _one(String("l.xml"), _linked_xml()), List[Input](), repo_files_of(files), src)
    assert_equal(c.packages[0].package, "src/low")
    assert_true(c.packages[0].found > 4)
    assert_equal(c.packages[0].linked_hit, 2)
    assert_equal(c.packages[0].own_hit, -1)


def test_a_run_that_loaded_no_shared_library_is_named() raises:
    """Its report holds a line of src/low, which the test itself links: the
    run is named and the line is in no row."""
    var xml = _xml(String(TEST) + _low(String('<line number="1" hits="1"/>')))
    var c = linked_census(_runs(), _one(String("l.xml"), xml), List[Input](), repo_files_of(_files()), _sources())
    assert_equal(len(c.packages), 0)
    assert_equal(len(c.not_loaded), 1)
    assert_equal(c.not_loaded[0], "//src/loader:loader test_load")
    assert_equal(len(c.no_record), 2)


def test_a_package_only_its_own_tests_ran_has_no_row() raises:
    """src/top's own test ran a line of it and the linked test none: the
    census is of the linked runs, so src/top is listed as without a line in
    one, and src/low's own numbers are not given."""
    var own = _xml(String('<class filename="src/top/top.mojo"><lines><line number="1" hits="1"/></lines></class>'))
    var runs = _runs(String("own\t//src/top:top\to.xml\n"))
    var c = linked_census(runs, _one(String("l.xml"), _linked_xml()), _one(String("o.xml"), own), repo_files_of(_files()), _sources())
    assert_equal(len(c.packages), 2)
    assert_equal(c.packages[0].package, "src/low")
    assert_equal(c.packages[0].own_hit, -1)
    assert_equal(c.packages[1].package, "src/so")
    assert_equal(len(c.no_record), 1)
    assert_equal(c.no_record[0], "src/top")


def test_a_package_with_no_executable_line_has_no_percentage() raises:
    var c = LinkedCensus()
    c.packages.append(LinkedPackage(String("src/low")))
    assert_true(linked_summary(c, _runs()).find("| `src/low` | not measured here | n/a | - | n/a |").or_else(-1) >= 0)


def test_no_run_gives_an_empty_census() raises:
    var runs = parse_linked_runs(String(""), String("runs"))
    var c = linked_census(runs, List[Input](), List[Input](), repo_files_of(_files()), _sources())
    assert_equal(len(c.packages), 0)
    assert_equal(
        linked_summary(c, runs),
        "## Linked tests (information, no threshold)\n\nLines that tests which load a shared library run in the"
        " libraries compiled into it: 0 linked run(s).\n",
    )


def test_summary_and_json_whole() raises:
    var runs = _runs(String("own\t//src/low:low\to.xml\nfailed\t//src/loader:loader test_slow\nunattributed\tlow_pb\n"))
    var c = linked_census(runs, _one(String("l.xml"), _linked_xml()), _one(String("o.xml"), _own_xml()), repo_files_of(_files()), _sources())
    c.not_loaded.append(String("//src/loader:loader test_offline"))
    assert_equal(
        linked_summary(c, runs),
        "## Linked tests (information, no threshold)\n\n"
        "Lines that tests which load a shared library run in the libraries compiled into it: 1 linked run(s) of `//src/so:so`.\n\n"
        "| package | own tests | linked tests | only linked tests | together |\n|---|---|---|---|---|\n"
        "| `src/low` | 50.00% (2/4) | 50.00% (2/4) | 1 | 75.00% (3/4) |\n"
        "| `src/so` | not measured here | 100.00% (1/1) | - | 100.00% (1/1) |\n"
        "\nRuns that did not build, so their lines are in no row:\n\n- `//src/loader:loader test_slow`\n"
        "\nLinked runs that measured no shared library (the test loaded none):\n\n- `//src/loader:loader test_offline`\n"
        "\nPackages compiled in, with no line in any linked run:\n\n- `src/top`\n"
        "\nLibraries compiled in whose sources the build does not attribute:\n\n- `low_pb`\n",
    )
    assert_equal(
        linked_json(c, runs),
        '{"linked_reports":1,"own_reports":1,"packages":['
        '{"package":"src/low","line_found":4,"own_hit":2,"linked_hit":2,"linked_only":1,"line_hit":3},'
        '{"package":"src/so","line_found":1,"own_hit":null,"linked_hit":1,"linked_only":null,"line_hit":1}],'
        '"libraries":["//src/so:so"],"failed":["//src/loader:loader test_slow"],'
        '"not_loaded":["//src/loader:loader test_offline"],"no_record":["src/top"],"unattributed":["low_pb"]}',
    )


def test_two_libraries_are_both_named() raises:
    var runs = _runs(String("library\t//src/so:other\n"))
    assert_true(linked_summary(LinkedCensus(), runs).find("1 linked run(s) of `//src/so:so`, `//src/so:other`.").or_else(-1) >= 0)


def _refused(text: String, want: String) raises:
    var said = String("")
    try:
        _ = parse_linked_runs(text, String("runs"))
    except e:
        said = String(e)
    assert_equal(said, want)


def test_a_malformed_record_is_refused_by_line() raises:
    _refused(String("owner\tsrc/low\nlinked\tname\n"), String("runs:2: not a record of linked runs"))
    _refused(String("own\tname\t\n"), String("runs:1: not a record of linked runs"))
    _refused(String("main\ta\tb\n"), String("runs:1: not a record of linked runs"))
    _refused(String("main\ta\n\nmain\tb\n"), String("runs:2: not a record of linked runs"))
    _refused(String("mian\ta\n"), String("runs:1: unknown record 'mian'"))


def _dir(name: String) raises -> String:
    var d = getenv("TMPDIR") + String("/") + name
    makedirs(d, exist_ok=True)
    return d


def _command(d: String) raises -> List[String]:
    """The command over a checkout written under `d`."""
    var files = _files()
    var src = _sources()
    var listed = List[UInt8]()
    for i in range(len(files)):
        var b = files[i].as_bytes()
        for k in range(len(b)):
            listed.append(b[k])
        listed.append(UInt8(0))
        if files[i] in src.texts:
            var at = d + String("/root/") + files[i]
            makedirs(String(at[byte=0:at.rfind("/").or_else(-1)]), exist_ok=True)
            write_text(at, src.texts[files[i]])
    write_text(d + "/files", String(from_utf8_lossy=listed))
    write_text(d + "/l.xml", _linked_xml())
    write_text(d + "/runs", String("main\tsrc/so/abi.mojo\nlinked\tt\t") + d + String("/l.xml\n"))
    var a = List[String]()
    a.append("linked")
    a.append("--runs")
    a.append(d + "/runs")
    a.append("--repo-files")
    a.append(d + "/files")
    a.append("--source-root")
    a.append(d + "/root")
    a.append("--summary-out")
    a.append(d + "/s.md")
    a.append("--result-out")
    a.append(d + "/r.json")
    return a^


def test_the_command_writes_both_outputs() raises:
    var d = _dir(String("linked_ok"))
    assert_equal(run(_command(d)), EXIT_OK)
    assert_true(read_text(d + "/s.md").find("| `src/low` | not measured here | 50.00% (2/4) | - | 50.00% (2/4) |").or_else(-1) >= 0)
    assert_true(read_text(d + "/r.json").find('"package":"src/low","line_found":4,"own_hit":null,"linked_hit":2').or_else(-1) >= 0)


def test_the_command_refuses_a_bad_line_or_report() raises:
    var d = _dir(String("linked_bad"))
    var a = _command(d)
    var more = a.copy()
    more.append("--mode")
    more.append("enforce")
    assert_equal(run(more), EXIT_USAGE)
    var tests = a.copy()
    tests.append("--include-tests")
    assert_equal(run(tests), EXIT_USAGE)
    var report = a.copy()
    report.append("--cobertura")
    report.append(d + "/l.xml")
    assert_equal(run(report), EXIT_USAGE)
    var short = List[String]()
    for i in range(len(a) - 2):
        short.append(a[i])
    assert_equal(run(short), EXIT_USAGE)
    write_text(d + "/runs", String("linked\tt\t") + d + String("/absent.xml\n"))
    assert_equal(run(a), EXIT_INPUT)
    # A path of no repository file is refused, not dropped.
    write_text(d + "/runs", String("linked\tt\t") + d + String("/l.xml\n"))
    write_text(d + "/l.xml", _xml(String('<class filename="src/low/gone.mojo"><lines><line number="1" hits="1"/></lines></class>')))
    assert_equal(run(a), EXIT_INPUT)


def main() raises:
    test_a_dependencys_lines_count_for_the_dependency()
    test_a_file_no_report_names_counts_unrun()
    test_a_run_that_loaded_no_shared_library_is_named()
    test_a_package_only_its_own_tests_ran_has_no_row()
    test_a_package_with_no_executable_line_has_no_percentage()
    test_no_run_gives_an_empty_census()
    test_summary_and_json_whole()
    test_two_libraries_are_both_named()
    test_a_malformed_record_is_refused_by_line()
    test_the_command_writes_both_outputs()
    test_the_command_refuses_a_bad_line_or_report()
    print("test_linked: PASS")
