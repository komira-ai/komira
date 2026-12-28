"""The checks of the DECIMAL-to-DOUBLE site tests: each query of
double_sites.tsv is run through libkomira against the tables pj, pd and pg (the
Parquet files the test declares), and the DOUBLE it answers for each group k
is compared with the DOUBLE DuckDB printed: bit for bit, except that a query
that calls a transcendental function is held within a few ulp on a platform
whose libm is not the oracle's (komira_plan_harness.libm_rule)."""

from std.testing import assert_equal, assert_true

from arrow.arrow_types import ArrowType
from decimal_compare_linked.session import Session
from komira_decimal_compare_conformance.answers import assert_no_problems
from jsonl.value_parsers.parse_float import parse_float_f64
from komira_plan_harness import (
    FloatCell,
    float_cells_match,
    is_oracle_host,
    transcendental_tolerance,
    ulp_distance,
)
from std.memory import bitcast


def site_tables() -> List[String]:
    """The tables the queries of double_sites.tsv read."""
    return ["pj", "pd", "pg"]


def check_double_site(
    mut session: Session, rows: List[List[String]], name: String
) raises:
    """Every group of the query `name` of `rows`, the rows of double_sites.tsv,
    answers the DOUBLE DuckDB answers (the text DuckDB prints reads back
    exactly), and no group is missing or extra."""
    var text = String("")
    var want_k = List[Int]()
    var want_text = List[String]()
    for r in range(len(rows)):
        ref cells = rows[r]
        assert_equal(len(cells), 4)
        if cells[0] != name:
            continue
        text = cells[1]
        want_k.append(Int(atol(cells[2])))
        want_text.append(cells[3])
    assert_true(len(want_k) >= 9, name + ": double_sites.tsv holds too few groups")

    var tol = transcendental_tolerance(text, is_oracle_host())
    var answer = session.run(text)
    var problems = List[String]()
    var seen = 0
    for b in range(answer.num_chunks()):
        ref batch = answer.chunk(b)
        ref kcol = batch.column_at(0)
        ref xcol = batch.column_at(1)
        if xcol.arrow_type != ArrowType.FLOAT64:
            assert_true(
                False,
                name + ": the answer is " + String(xcol.arrow_type) + ", not DOUBLE",
            )
        var xs = xcol.as_primitive[DType.float64]()
        var ks = kcol.as_primitive[DType.int64]()
        for i in range(batch.num_rows()):
            var k = Int(ks.get(i))
            var found = -1
            for j in range(len(want_k)):
                if want_k[j] == k:
                    found = j
            seen += 1
            if found < 0:
                problems.append(name + ": group " + String(k) + " is not in DuckDB's answer")
                continue
            var want = parse_float_f64(
                want_text[found].as_bytes(), 0, want_text[found].byte_length()
            )
            var got = xs.get(i)
            var want_bits = bitcast[DType.uint64](want)
            var got_bits = bitcast[DType.uint64](got)
            if not float_cells_match(
                FloatCell(False, False, want_bits),
                FloatCell(False, False, got_bits),
                tol,
                64,
            ):
                problems.append(
                    name
                    + " group "
                    + String(k)
                    + ": DuckDB gives "
                    + want_text[found]
                    + ", komira "
                    + String(got)
                    + " ("
                    + String(ulp_distance(want_bits, got_bits, 64))
                    + " ulp apart, "
                    + String(tol)
                    + ")"
                )
    if seen != len(want_k):
        problems.append(
            name
            + ": DuckDB answers "
            + String(len(want_k))
            + " groups, komira "
            + String(seen)
        )
    assert_no_problems(problems)


def check_reviewer_group_sums(mut session: Session) raises:
    """DuckDB's own numbers for the two integer sums at which a one-rounding
    conversion differs: group 7 sums to -(2^64) - 2^11 - 1 and group 10 to
    -(2^70) - 2^17 - 1, and `sum(v) * 1e0` over them is -1.8446744073709552e+19
    and -1.1805916207174113e+21 (a single correctly rounded conversion gives
    ...556e+19 and ...116e+21)."""
    var answer = session.run(
        "select k, sum(v) * 1e0 as x from pj where k = 7 or k = 10 group by k"
    )
    var seen = 0
    for b in range(answer.num_chunks()):
        ref batch = answer.chunk(b)
        var ks = batch.column_at(0).as_primitive[DType.int64]()
        var xs = batch.column_at(1).as_primitive[DType.float64]()
        for i in range(batch.num_rows()):
            var want_text = String("-1.8446744073709552e+19")
            if ks.get(i) == Int64(10):
                want_text = String("-1.1805916207174113e+21")
            var want = parse_float_f64(
                want_text.as_bytes(), 0, want_text.byte_length()
            )
            assert_true(
                xs.get(i) == want,
                "group " + String(ks.get(i)) + ": " + String(xs.get(i)),
            )
            seen += 1
    assert_equal(seen, 2)
