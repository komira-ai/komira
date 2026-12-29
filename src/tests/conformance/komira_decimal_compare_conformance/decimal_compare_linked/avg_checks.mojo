"""The checks of the AVG site tests: each query of avg_sites.tsv is run through
libkomira against the tables pj, pd and pa (the Parquet files the test
declares), and the DOUBLE it answers for each group k is compared, bit for bit,
with the DOUBLE DuckDB's own avg() printed (`printf('%.17e')`: eighteen
significant digits, which read back to the same double)."""

from std.memory import bitcast
from std.testing import assert_equal, assert_true

from arrow.arrow_types import ArrowType
from decimal_compare_linked.session import Session
from komira_decimal_compare_conformance.answers import assert_no_problems
from jsonl.value_parsers.parse_float import parse_float_f64


def avg_tables() -> List[String]:
    """The tables the queries of avg_sites.tsv read."""
    return ["pj", "pd", "pa"]


def _bits_text(x: Float64) -> String:
    return String(bitcast[DType.uint64](x))


def check_avg_query(
    mut session: Session, rows: List[List[String]], name: String
) raises:
    """Every row the query `name` of `rows`, the rows of avg_sites.tsv, answers
    has DuckDB's DOUBLE for its group, as the same 64 bits, and every group
    DuckDB answers has a row."""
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
    assert_true(len(want_k) >= 1, name + ": avg_sites.tsv holds no group")

    var answer = session.run(text)
    var problems = List[String]()
    var found = List[Bool]()
    for _ in range(len(want_k)):
        found.append(False)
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
            var at = -1
            for j in range(len(want_k)):
                if want_k[j] == k:
                    at = j
            if at < 0:
                problems.append(name + ": group " + String(k) + " is not in DuckDB's answer")
                continue
            found[at] = True
            var want = parse_float_f64(
                want_text[at].as_bytes(), 0, want_text[at].byte_length()
            )
            var got = xs.get(i)
            if bitcast[DType.uint64](got) != bitcast[DType.uint64](want):
                problems.append(
                    name
                    + " group "
                    + String(k)
                    + ": DuckDB gives "
                    + want_text[at]
                    + " (bits "
                    + _bits_text(want)
                    + "), komira "
                    + String(got)
                    + " (bits "
                    + _bits_text(got)
                    + ")"
                )
    for j in range(len(want_k)):
        if not found[j]:
            problems.append(name + ": group " + String(want_k[j]) + " has no row")
    assert_no_problems(problems)
