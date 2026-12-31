# =============================================================================
# test_run_plan_asof: an as-of join node runs over CSV and Parquet leaves and
# answers what DuckDB's ASOF LEFT JOIN answers
# =============================================================================
#
# Covers: a PLAN_ASOF_JOIN node (`LogicalPlan.asof_join`) over the plans of
# `read_parquet(...)` and `read_csv(...)` leaves, built in this process, runs
# through the published libkomira (`komira_plan_stream`: optimize, lower to a
# right SINK_COLLECT segment and a left SINK_ASOF_JOIN segment, run on the
# pipeline), Parquet on 3 workers and CSV on 1, and its
# rows equal the pinned DuckDB's answer to the same ASOF LEFT JOIN over the
# same files, as a multiset (the node emits its left rows in its sorted
# order).
#
# The files and answers are the `:asof_oracle` action in BUCK:
# tests/asof/data.sql writes the trades t, the quotes q (and q2, the same
# rows in another order), and the empty e and te, as Parquet in row groups of
# 3 rows and as CSV; each line of tests/asof/cases.sql is one ASOF LEFT JOIN
# DuckDB answers, written `<case>_<parquet|csv>.tsv`. Its columns are the
# node's own (the left side's, then the right side's, `_right` on a name the
# left side uses), so the answer is compared with the node's rows directly.
# This file states each case's node: the columns of each side, the key pairs,
# the ASOF columns and the direction (`>=` is BACKWARD, `<=` FORWARD).
#
# The tables hold, unsorted: a trade between two quotes of its symbol, one at
# a quote's time, one before every quote of its symbol, one after every quote
# of its symbol, a symbol with no quote, a NULL symbol and a NULL time on each
# side, and two quotes of B at the same time 15.
#
# What each test proves:
#   * test_backward_and_forward_keyed_match_duckdb: per symbol, `>=` matches
#     the latest quote at or before the trade and `<=` the earliest at or
#     after it; an equal time matches; a trade with no such quote, a NULL
#     symbol, a NULL time or a symbol with no quote keeps its row with NULL
#     quote columns; groups do not mix.
#   * test_no_key_matches_duckdb: with no key every quote is one group, the
#     NULL-symbol quote included.
#   * test_timestamp_asof_column_matches_duckdb: a TIMESTAMP ASOF column, read
#     from Parquet, is walked as its instants.
#   * test_a_csv_timestamp_column_is_refused_at_lower: komira's CSV reader
#     infers no TIMESTAMP (it reads the column as text, where DuckDB's reads a
#     timestamp) and SQL has no CAST to TIMESTAMP, so the same columns read
#     from CSV are a LOWERING_ASOF_UNSERVED refusal naming string, not an
#     answer.
#   * test_two_keys_match_duckdb: two key pairs (VARCHAR and BIGINT) both
#     have to match.
#   * test_tied_right_rows_match_duckdb: of two quotes at one time, the one
#     first in the file is the match in both directions, and swapping their
#     order in the file swaps the answer, as in DuckDB.
#   * test_empty_sides_match_duckdb: no quote gives every trade with NULL
#     quote columns; no trade gives no row, at the node's columns.
#   * test_every_case_is_run: every answer the oracle writes belongs to one of
#     the tests above, and every case they name has an answer.
#   * test_an_asof_column_of_another_type_is_refused_at_lower: ASOF columns of
#     VARCHAR are a LOWERING_ASOF_UNSERVED refusal at step lower, not run.
#   * test_a_wrong_library_fails_every_check: each test above but
#     test_every_case_is_run, which runs no plan, fails on the wrong-row
#     stand-in, once answering every call and once refusing every call.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from arrow.record_batch import RecordBatch
from komira_plan_harness import (
    CanonPolicy,
    compare_canon,
    duckdb_tsv_canon,
    parse_duckdb_tsv,
    render_batch,
)
from komira_so_door import (
    LIBKOMIRA,
    REFUSED_AT_LOWER,
    Check,
    require_each_fails,
)
from komira_sql_door import SqlDoor, only_batch, open_sql_door
from plan_ir.logical_plan import (
    ASOF_BACKWARD,
    ASOF_FORWARD,
    AsofTolerance,
    LogicalPlan,
)
from runtime_paths import data_path, read_data

# The column shapes of the cases: the left side's and the right side's
# columns, and the ASOF column of both.
comptime _INT = 0  # t(id, sym, ts) and q(sym, ts, px, qid) on ts
comptime _TS = 1  # t(id, sym, tts) and q(sym, tts, px, qid) on tts
comptime _TWO = 2  # t(id, sym, ts) and q(sym, qid, ts, px) on ts, keys sym and id=qid

comptime _NO_KEY = 0
comptime _SYM = 1


struct _Case(Copyable, Movable):
    var name: String
    var left: String
    var right: String
    var shape: Int
    var keys: Int
    var strategy: UInt8

    def __init__(
        out self,
        var name: String,
        var left: String,
        var right: String,
        shape: Int,
        keys: Int,
        strategy: UInt8,
    ):
        self.name = name^
        self.left = left^
        self.right = right^
        self.shape = shape
        self.keys = keys
        self.strategy = strategy


def _keyed() -> List[_Case]:
    var out = List[_Case]()
    out.append(_Case("backward_keyed", "t", "q", _INT, _SYM, ASOF_BACKWARD))
    out.append(_Case("forward_keyed", "t", "q", _INT, _SYM, ASOF_FORWARD))
    return out^


def _no_key() -> List[_Case]:
    var out = List[_Case]()
    out.append(_Case("backward_no_key", "t", "q", _INT, _NO_KEY, ASOF_BACKWARD))
    out.append(_Case("forward_no_key", "t", "q", _INT, _NO_KEY, ASOF_FORWARD))
    return out^


def _timestamp() -> List[_Case]:
    var out = List[_Case]()
    out.append(_Case("backward_timestamp", "t", "q", _TS, _SYM, ASOF_BACKWARD))
    out.append(_Case("forward_timestamp", "t", "q", _TS, _SYM, ASOF_FORWARD))
    return out^


def _two_keys() -> List[_Case]:
    var out = List[_Case]()
    out.append(_Case("backward_two_keys", "t", "q", _TWO, _SYM, ASOF_BACKWARD))
    return out^


def _ties() -> List[_Case]:
    # The cases over q (quote 4 first) are `_keyed()`'s; these are over q2,
    # the same rows with quote 5 first.
    var out = List[_Case]()
    out.append(
        _Case("backward_ties_reordered", "t", "q2", _INT, _SYM, ASOF_BACKWARD)
    )
    out.append(
        _Case("forward_ties_reordered", "t", "q2", _INT, _SYM, ASOF_FORWARD)
    )
    return out^


def _empty() -> List[_Case]:
    var out = List[_Case]()
    out.append(
        _Case("backward_empty_right", "t", "e", _INT, _SYM, ASOF_BACKWARD)
    )
    out.append(
        _Case("backward_empty_left", "te", "q", _INT, _SYM, ASOF_BACKWARD)
    )
    return out^


def _kinds(name: String) -> List[String]:
    """The leaf kinds a case has an answer over: the empty tables and the
    TIMESTAMP cases are Parquet only (komira's CSV reader reads a timestamp as
    text; `test_a_csv_timestamp_column_is_refused_at_lower`)."""
    var out: List[String] = ["parquet"]
    if (
        not name.endswith("_empty_right")
        and not name.endswith("_empty_left")
        and not name.endswith("_timestamp")
    ):
        out.append("csv")
    return out^


def _side(door: SqlDoor, cols: String, stem: String, kind: String) raises -> LogicalPlan:
    var file = stem + "." + kind
    return door.bind(
        "SELECT " + cols + " FROM read_" + kind + "('" + data_path(file) + "')"
    )


def _node(door: SqlDoor, c: _Case, kind: String) raises -> LogicalPlan:
    var lcols = String("id, sym, ts")
    var rcols = String("sym, ts, px, qid")
    var on = String("ts")
    var lkeys = List[String]()
    var rkeys = List[String]()
    if c.keys == _SYM:
        lkeys.append("sym")
        rkeys.append("sym")
    if c.shape == _TS:
        lcols = "id, sym, tts"
        rcols = "sym, tts, px, qid"
        on = "tts"
    elif c.shape == _TWO:
        rcols = "sym, qid, ts, px"
        lkeys.append("id")
        rkeys.append("qid")
    return LogicalPlan.asof_join(
        _side(door, lcols, c.left, kind),
        _side(door, rcols, c.right, kind),
        lkeys^,
        rkeys^,
        on,
        on,
        c.strategy,
        AsofTolerance.none(),
    )


def _check(
    library: Int, c: _Case, kind: String, workers: Int, mut problems: List[String]
) raises:
    var name = c.name + "_" + kind
    var label = name + " on " + String(workers) + " workers"
    var door = open_sql_door(library, workers=workers)
    var plan = _node(door, c, kind)
    var batch: RecordBatch
    try:
        batch = only_batch(door.run(plan))
    except e:
        problems.append(label + ": " + String(e))
        return
    var actual = render_batch(batch, CanonPolicy.unordered())
    try:
        var expected = duckdb_tsv_canon(
            parse_duckdb_tsv(read_data(name + ".tsv")), actual
        )
        var report = compare_canon(expected, actual)
        if not report.ok():
            problems.append(label + ": " + String(report))
    except e:
        problems.append(label + ": " + String(e))


def _workers(kind: String) -> Int:
    """Parquet runs on 3 workers (its row groups of 3 rows are several
    morsels, so the left and right sides are collected from several workers);
    CSV on 1. `pipeline_exec`'s test_asof_plan runs the segment on 1 to 7."""
    if kind == "parquet":
        return 3
    return 1


def _check_all(library: Int, cases: List[_Case]) raises:
    var problems = List[String]()
    for i in range(len(cases)):
        var kinds = _kinds(cases[i].name)
        for k in range(len(kinds)):
            _check(library, cases[i], kinds[k], _workers(kinds[k]), problems)
    var text = String("")
    for i in range(len(problems)):
        text += "\n  " + problems[i]
    assert_equal(len(problems), 0, text)


def _backward_and_forward_keyed_match_duckdb(library: Int) raises:
    _check_all(library, _keyed())


def _no_key_matches_duckdb(library: Int) raises:
    _check_all(library, _no_key())


def _timestamp_asof_column_matches_duckdb(library: Int) raises:
    _check_all(library, _timestamp())


def _two_keys_match_duckdb(library: Int) raises:
    _check_all(library, _two_keys())


def _tied_right_rows_match_duckdb(library: Int) raises:
    _check_all(library, _ties())
    # The answers themselves differ: trade 4 (B at 15) takes quote 4 from q
    # and quote 5 from q2, in both directions.
    var names: List[String] = [
        "backward_keyed_parquet",
        "backward_ties_reordered_parquet",
        "forward_keyed_parquet",
        "forward_ties_reordered_parquet",
    ]
    var want: List[String] = ["4", "5", "4", "5"]
    for i in range(len(names)):
        var found = False
        for line in read_data(names[i] + ".tsv").split("\n"):
            var cells = String(line).split("\t")
            if len(cells) == 7 and cells[0] == "4":
                assert_equal(String(cells[6]), want[i], names[i])
                found = True
        assert_true(found, names[i] + " holds trade 4")


def _empty_sides_match_duckdb(library: Int) raises:
    _check_all(library, _empty())


def test_every_case_is_run() raises:
    var named = List[String]()
    var groups = List[List[_Case]]()
    groups.append(_keyed())
    groups.append(_no_key())
    groups.append(_timestamp())
    groups.append(_two_keys())
    groups.append(_ties())
    groups.append(_empty())
    for g in range(len(groups)):
        for i in range(len(groups[g])):
            var kinds = _kinds(groups[g][i].name)
            for k in range(len(kinds)):
                named.append(groups[g][i].name + "_" + kinds[k])
    var answered = 0
    for line in read_data("cases.sql").split("\n"):
        var l = String(line)
        if not l.startswith("COPY ("):
            continue
        answered += 1
        var tsv = l.rfind(".tsv'").or_else(-1)
        var to = l.rfind(") TO '").or_else(-1)
        var name = String(l[byte = to + 6 : tsv])
        var found = False
        for i in range(len(named)):
            if named[i] == name:
                found = True
        assert_true(found, "no test runs case " + name)
    for i in range(len(named)):
        assert_true(read_data(named[i] + ".tsv").byte_length() > 0, named[i])
    assert_equal(answered, 18)


def _an_asof_column_of_another_type_is_refused_at_lower(library: Int) raises:
    var door = open_sql_door(library, workers=1)
    var keys = List[String]()
    var plan = LogicalPlan.asof_join(
        _side(door, "id, sym", "t", "parquet"),
        _side(door, "sym, qid", "q", "parquet"),
        keys.copy(),
        keys.copy(),
        "sym",
        "sym",
        ASOF_BACKWARD,
        AsofTolerance.none(),
    )
    var r = door.refusal(plan)
    assert_equal(r.step, REFUSED_AT_LOWER)
    assert_equal(r.code, "LOWERING_ASOF_UNSERVED")
    assert_true(
        r.message.startswith("lower: LOWERING_ASOF_UNSERVED: "), r.message
    )
    assert_true("ASOF columns are" in r.message, r.message)


def _a_csv_timestamp_column_is_refused_at_lower(library: Int) raises:
    var door = open_sql_door(library, workers=1)
    var keys: List[String] = ["sym"]
    var plan = LogicalPlan.asof_join(
        _side(door, "id, sym, tts", "t", "csv"),
        _side(door, "sym, tts, px, qid", "q", "csv"),
        keys.copy(),
        keys.copy(),
        "tts",
        "tts",
        ASOF_BACKWARD,
        AsofTolerance.none(),
    )
    var r = door.refusal(plan)
    assert_equal(r.step, REFUSED_AT_LOWER)
    assert_true(
        "the ASOF columns are string and string" in r.message, r.message
    )


def test_backward_and_forward_keyed_match_duckdb() raises:
    _backward_and_forward_keyed_match_duckdb(LIBKOMIRA)


def test_no_key_matches_duckdb() raises:
    _no_key_matches_duckdb(LIBKOMIRA)


def test_timestamp_asof_column_matches_duckdb() raises:
    _timestamp_asof_column_matches_duckdb(LIBKOMIRA)


def test_two_keys_match_duckdb() raises:
    _two_keys_match_duckdb(LIBKOMIRA)


def test_tied_right_rows_match_duckdb() raises:
    _tied_right_rows_match_duckdb(LIBKOMIRA)


def test_empty_sides_match_duckdb() raises:
    _empty_sides_match_duckdb(LIBKOMIRA)


def test_an_asof_column_of_another_type_is_refused_at_lower() raises:
    _an_asof_column_of_another_type_is_refused_at_lower(LIBKOMIRA)


def test_a_csv_timestamp_column_is_refused_at_lower() raises:
    _a_csv_timestamp_column_is_refused_at_lower(LIBKOMIRA)


def test_a_wrong_library_fails_every_check() raises:
    var names = List[String]()
    var checks = List[Check]()
    names.append("backward_and_forward_keyed_match_duckdb")
    checks.append(_backward_and_forward_keyed_match_duckdb)
    names.append("no_key_matches_duckdb")
    checks.append(_no_key_matches_duckdb)
    names.append("timestamp_asof_column_matches_duckdb")
    checks.append(_timestamp_asof_column_matches_duckdb)
    names.append("two_keys_match_duckdb")
    checks.append(_two_keys_match_duckdb)
    names.append("tied_right_rows_match_duckdb")
    checks.append(_tied_right_rows_match_duckdb)
    names.append("empty_sides_match_duckdb")
    checks.append(_empty_sides_match_duckdb)
    names.append("an_asof_column_of_another_type_is_refused_at_lower")
    checks.append(_an_asof_column_of_another_type_is_refused_at_lower)
    names.append("a_csv_timestamp_column_is_refused_at_lower")
    checks.append(_a_csv_timestamp_column_is_refused_at_lower)
    require_each_fails(names, checks)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
