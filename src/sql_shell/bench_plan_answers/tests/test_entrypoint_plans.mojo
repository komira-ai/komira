# The benchmark program run as a whole over stored plans: a command line with
# `--plans`, the pinned DuckDB, the staged TPC-H scale factor 1 files and the
# plans the plan writer made, from its arguments to its exit status and the
# files it leaves.
#
# The pinned DuckDB, the staged files and the plans are build outputs
# (//third_party/duckdb:duckdb, //src/tpch_answers:tpch_sf1,
# //src/sql_shell:bench_plans). The files are reached from a scratch cache
# directory by a link, so the dataset lock the run writes lands in the scratch
# directory and the staged tree is not touched.
#
# What each test proves:
# - test_a_command_line_with_plans_runs_a_query_and_records_its_answer: TPC-H q6,
#   run with `--plans` over the stored plans and the staged files, exits 0 and
#   writes a warm result with one cell for tpch/q6 whose komira side ran from
#   the stored plan (stage EXEC_OK, one row), whose values are IDENTICAL to
#   DuckDB's, whose verdict is PASS, under the environment the flags gave; the
#   arm is named in arm.json and the query's digest is written beside the
#   result.
# - test_a_plans_directory_without_the_query_exits_1_and_records_the_refusal: the
#   same command line over a directory of plans whose index is empty exits 1 and
#   writes a warm result whose one cell is refused as
#   UNSUPPORTED:no_stored_plan, with no komira side.

from std.ffi import external_call
from std.os import makedirs
from std.os.path import exists
from std.pathlib import Path
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from bench_corpus import Query, suite
from bench_report import parse_result_json
from runtime_paths import data_path, test_tmpdir

from bench_plan_index import PLAN_INDEX_FILE
from bench_runner import run_entrypoint

comptime _QUERY = "q6"


def _words(text: String) -> List[String]:
    var out = List[String]()
    for p in text.split(" "):
        out.append(String(p))
    return out^


def _q6() raises -> Query:
    var queries = suite(String("tpch")).queries.copy()
    for i in range(len(queries)):
        if queries[i].id == _QUERY:
            return queries[i].copy()
    raise Error("the tpch suite holds no " + String(_QUERY))


def _link(var target: String, var link: String) raises:
    # SAFETY: both NUL-terminated views are owned by locals held alive across
    # the synchronous syscall.
    var rc = external_call["symlink", Int32](
        target.as_c_string_slice().unsafe_ptr(),
        link.as_c_string_slice().unsafe_ptr(),
    )
    if Int(rc) != 0:
        raise Error("symlink " + link + " -> " + target + " failed")


def _line(dir: String, plans: String) raises -> String:
    """The whole command line of the run in `dir`: the staged files are reached
    through `<dir>/cache`, the output goes to `<dir>/out`."""
    return (
        String("--duckdb ") + data_path(String("duckdb")) + String(" --cache-dir ") + dir + String("/cache")
        + String(" --out-dir ") + dir + String("/out --dataset tpch --scale sf1 --suite tpch --query ") + String(_QUERY)
        + String(" --sql-file ") + dir + String("/q.sql --plans ") + plans
        + String(" --hostclass test-class --cpu-model test-cpu --os linux --komira-version test-version")
        + String(" --cores 4 --mem-bytes 8589934592 --threads 4 --memory-limit-bytes 4294967296 --warm-sweeps 1 --warm-reps 1 --pass-max 1000000")
    )


def _stage(name: String) raises -> String:
    var dir = test_tmpdir() + "/" + name
    makedirs(dir + "/cache/tpch", exist_ok=True)
    _link(data_path(String("tpch_data")) + "/tpch/sf1", dir + "/cache/tpch/sf1")
    Path(dir + "/q.sql").write_text(_q6().text + String("\n"))
    return dir^


def test_a_command_line_with_plans_runs_a_query_and_records_its_answer() raises:
    var dir = _stage(String("entry_plans_q6"))
    assert_equal(run_entrypoint(_words(_line(dir, data_path(String("plans"))))), 0)

    var result = parse_result_json(Path(dir + "/out/warm/result.json").read_text())
    assert_equal(len(result.cells), 1)
    ref cell = result.cells[0]
    assert_equal(cell.suite, String("tpch"))
    assert_equal(cell.id, String("tpch/") + String(_QUERY))
    assert_equal(cell.stage.text(), String("EXEC_OK"))
    assert_equal(cell.value.text(), String("IDENTICAL"))
    assert_equal(cell.verdict, String("PASS"))
    assert_equal(cell.komira.value().rows, 1)
    assert_equal(cell.duckdb.value().rows, 1)
    assert_equal(result.env.hostclass, String("test-class"))
    assert_equal(result.env.duckdb.pin, String("PINNED"))
    assert_equal(result.env.dataset_lock_sha256.byte_length(), 64)
    assert_true(exists(dir + "/cache/locks/tpch_sf1.lock"))
    assert_true(Path(dir + "/out/arm.json").read_text().find("stored_plan").or_else(-1) >= 0)
    assert_equal(
        Path(dir + "/out/queries.sha256").read_text().split("\n")[0],
        String("tpch/q6 ") + _q6().sha256(),
    )


def test_a_plans_directory_without_the_query_exits_1_and_records_the_refusal() raises:
    var dir = _stage(String("entry_plans_empty"))
    makedirs(dir + "/empty_plans", exist_ok=True)
    Path(dir + "/empty_plans/" + String(PLAN_INDEX_FILE)).write_text("")
    assert_equal(run_entrypoint(_words(_line(dir, dir + "/empty_plans"))), 1)

    var result = parse_result_json(Path(dir + "/out/warm/result.json").read_text())
    assert_equal(len(result.cells), 1)
    ref cell = result.cells[0]
    assert_equal(cell.id, String("tpch/") + String(_QUERY))
    assert_equal(cell.stage.text(), String("UNSUPPORTED:no_stored_plan"))
    assert_false(Bool(cell.komira))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
