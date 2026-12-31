# =============================================================================
# test_run_sql_partition_topn: the top N rows per group, `WHERE rn <= N` over
# ROW_NUMBER or RANK, through libkomira equal the pinned DuckDB
# =============================================================================
#
# Covers: the published libkomira (the query bound in this process by
# komira_sql_door's `SqlDoor`, its plan run by `komira_plan_stream`) over a
# Parquet table DuckDB wrote (the :partition_topn_oracle action in BUCK)
# answers what the pinned DuckDB answers for each case of
# tests/partition_topn/cases.sql, on one and three workers. The optimizer
# fuses `rn <= K` and `rn < K` over a window that holds one ROW_NUMBER or RANK
# into a partition top-n; `rn <= 0` and `rn < 1` are not fused and run as the
# window and a filter.
#
# DuckDB writes top.parquet (tests/partition_topn/data.sql) and answers each
# case; the door runs the same text over the same file and its batch must
# equal DuckDB's rows, each column of the type the table or the window gives
# it.
#
# Two cases are not here: test_at_most_n_is_cut_as_a_partition_top_n and
# test_at_most_n_equals_the_forms_that_are_not_fused read the sink of the plan
# the engine lowers, which libkomira does not expose; they are in
# test_run_sql_engine_internals.
#
#   test_row_number_at_most_n_equals_duckdb   rn <= 2 per group of a VARCHAR
#                                             key with a NULL group and a group
#                                             of one row, ties of the first
#                                             ORDER BY key broken by the second,
#                                             and the same filter as QUALIFY over
#                                             an inline ROW_NUMBER;
#                                             rn < 3 with rn in the output;
#                                             one BIGINT key and one order key;
#                                             no PARTITION BY; a K past every
#                                             group's size; a WHERE under the
#                                             window and an ORDER BY over it,
#                                             in DuckDB's order.
#   test_rank_at_most_n_keeps_every_tie_as_duckdb_does
#                                             RANK() <= 2 with 30 tied rows per
#                                             group (VARCHAR key and a BIGINT
#                                             key, past the kernel's heap of
#                                             k + 16); rk < 3 over a DOUBLE key
#                                             with an INTEGER partition key that
#                                             holds NULL; every row ranked over
#                                             an order key with NULLs, which
#                                             rank last in DESC.
#   test_at_most_zero_keeps_no_row_as_duckdb_does
#                                             rn <= 0 and rk < 1: no row, the
#                                             query's columns.
#   test_every_case_is_run                    each case of cases.sql belongs to
#                                             one of the tests above.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import RecordBatch
from komira_plan_harness import (
    CanonPolicy,
    compare_canon,
    duckdb_tsv_canon,
    parse_duckdb_tsv,
    render_batch,
)
from komira_sql_door import SqlDoor
from runtime_paths import data_path, read_data


struct _Case(Copyable, Movable):
    var name: String
    var query: String

    def __init__(out self, var name: String, var query: String):
        self.name = name^
        self.query = query^


def _cases() raises -> List[_Case]:
    """Every `COPY (<query>) TO '<name>.tsv' ...;` line of cases.sql."""
    var out = List[_Case]()
    var text = read_data("cases.sql")
    for line in text.split("\n"):
        var l = String(line)
        if not l.startswith("COPY ("):
            continue
        var to = l.rfind(") TO '").or_else(-1)
        var tsv = l.rfind(".tsv'").or_else(-1)
        assert_true(to > 0 and tsv > to, "a COPY line of cases.sql: " + l)
        out.append(
            _Case(String(l[byte = to + 6 : tsv]), String(l[byte=6:to]))
        )
    return out^


def _query(name: String) raises -> String:
    """The query of case `name`, reading the file the oracle wrote."""
    var cases = _cases()
    for i in range(len(cases)):
        if cases[i].name == name:
            return _local(cases[i].query)
    raise Error("cases.sql holds no case " + name)


def _local(query: String) raises -> String:
    """`query` reading the file the oracle wrote."""
    return query.replace(
        "'top.parquet'", "'" + data_path("top.parquet") + "'"
    )


def _column_type(name: String) -> ArrowType:
    """The type a column of a case has: the table's, BIGINT for a ROW_NUMBER
    or RANK, NULL for a name this test does not know."""
    if name == "id" or name == "q" or name == "o" or name == "k":
        return ArrowType.INT64
    if name == "rn" or name == "rk":
        return ArrowType.INT64
    if name == "g":
        return ArrowType.STRING
    if name == "p":
        return ArrowType.INT32
    if name == "x":
        return ArrowType.FLOAT64
    return ArrowType.NULL


def _type_problem(ref batch: RecordBatch) -> String:
    """The first column whose type is not the one expected, or ""."""
    for c in range(batch.schema.num_columns()):
        var n = batch.schema.field_name(c)
        var want = _column_type(n)
        if want == ArrowType.NULL:
            return "column " + n + " has no expected type in this test"
        var t = batch.schema.field_arrow_type(c)
        if t != want:
            return "column " + n + " is " + String(t) + ", expected " + String(want)
    return ""


def _check(
    name: String, workers: Int, total: Bool, mut problems: List[String]
) raises:
    var label = name + " on " + String(workers) + " workers"
    var door = SqlDoor.open(workers=workers)
    var out = door.ask(_query(name))
    if out.refused():
        problems.append(
            label + ": refused at " + out.step + ": " + out.reason
        )
        return
    if out.table.value().num_chunks() != 1:
        problems.append(
            label + ": " + String(out.table.value().num_chunks()) + " batches"
        )
        return
    var batch = out^.only_batch()
    var typed = _type_problem(batch)
    if typed != "":
        problems.append(label + ": " + typed)
    var policy = CanonPolicy.total() if total else CanonPolicy.unordered()
    var actual = render_batch(batch, policy^)
    try:
        var expected = duckdb_tsv_canon(
            parse_duckdb_tsv(read_data(name + ".tsv")), actual
        )
        var report = compare_canon(expected, actual)
        if not report.ok():
            problems.append(label + ": " + String(report))
    except e:
        problems.append(label + ": " + String(e))


def _check_all(var names: List[String], total: Bool = False) raises:
    var problems = List[String]()
    for i in range(len(names)):
        _check(names[i], 1, total, problems)
        _check(names[i], 3, total, problems)
    var text = String("")
    for i in range(len(problems)):
        text += "\n  " + problems[i]
    assert_equal(len(problems), 0, text)


def _row_number() -> List[String]:
    var out = List[String]()
    out.append("rn_le_2")
    out.append("qualify_rn_le_2")
    out.append("rn_lt_3_kept")
    out.append("rn_one_int_key")
    out.append("rn_no_partition")
    out.append("rn_k_past_every_group")
    return out^


def _ordered() -> List[String]:
    var out = List[String]()
    out.append("rn_over_where_ordered")
    return out^


def _rank() -> List[String]:
    var out = List[String]()
    out.append("rank_le_2_ties")
    out.append("rank_ties_one_int_key")
    out.append("rank_lt_3_null_partition")
    out.append("rank_null_order_keys_last")
    return out^


def _no_row() -> List[String]:
    var out = List[String]()
    out.append("rn_le_0")
    out.append("rank_lt_1")
    return out^


def test_row_number_at_most_n_equals_duckdb() raises:
    _check_all(_row_number())
    _check_all(_ordered(), total=True)


def test_rank_at_most_n_keeps_every_tie_as_duckdb_does() raises:
    _check_all(_rank())


def test_at_most_zero_keeps_no_row_as_duckdb_does() raises:
    _check_all(_no_row())


def test_every_case_is_run() raises:
    var known = _row_number()
    known.extend(_ordered())
    known.extend(_rank())
    known.extend(_no_row())
    var cases = _cases()
    assert_equal(len(cases), len(known), "cases in cases.sql")
    for i in range(len(cases)):
        var found = False
        for j in range(len(known)):
            if cases[i].name == known[j]:
                found = True
        assert_true(found, cases[i].name + " belongs to no test")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
