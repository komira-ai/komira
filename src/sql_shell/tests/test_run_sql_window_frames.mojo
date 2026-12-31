# =============================================================================
# test_run_sql_window_frames: ROWS and RANGE frames through the published
# libkomira equal the pinned DuckDB
# =============================================================================
#
# Covers: the published libkomira, over two Parquet tables DuckDB wrote (the
# :window_frames_oracle action in BUCK), answers what the pinned DuckDB answers
# for each case of tests/window_frames/cases.sql, on one and three workers:
# ROWS frames (sliding, empty at a partition's edge, running and tail,
# descending, offsets past the partition) with sum, count, avg, min, max,
# first_value, last_value and nth_value, and RANGE frames with offsets over a
# BIGINT key with ties and NULLs, an INTEGER key with an offset past 32 bits
# and a DOUBLE key with NaN, infinities, -0.0 and NULL, with keys at the ends
# of BIGINT and INTEGER range; no PARTITION BY, ranking and LAG ignoring their
# frame, a WHERE and no row; every case is run; no case holds a frame whose
# DuckDB answer changes from run to run; a RANGE bound that leaves the key's
# type is refused by libkomira at step execute with DuckDB's overflow error, and
# a frame DuckDB refuses fails at step bind (in this process, before the plan
# reaches libkomira) with DuckDB's reason.
#
# For `RANGE BETWEEN UNBOUNDED PRECEDING AND n PRECEDING` and `RANGE BETWEEN
# n FOLLOWING AND UNBOUNDED FOLLOWING`, DuckDB v1.5.6 starts its search for
# the offset bound from a row index it reads out of a bound vector those
# shapes never compute. Where that index lands inside a run of two or more
# keys equal to the bound value, DuckDB answers with it, so the same query
# over the same table answers differently from run to run. Where no two rows
# of a partition hold a bound value as their key, that index cannot change
# DuckDB's answer, so the cases order those two shapes by e and g
# (data.sql), and test_no_one_sided_range_frame_meets_a_tied_bound holds
# every case to that.
#
# DuckDB writes frames.parquet and edge.parquet (tests/window_frames/data.sql)
# and answers each case of tests/window_frames/cases.sql; komira_sql_door's
# `SqlDoor` binds the same text over the same files in this process and
# libkomira (`komira_plan_stream`) runs its plan, on one worker and on three,
# and its batch must equal DuckDB's rows, each column of the type its alias
# names.
#
#   test_rows_frames_equal_duckdb             sum, count, count(*), avg, min
#                                             and max over a sliding ROWS
#                                             frame; frames empty at a
#                                             partition's edge (NULL, and a
#                                             count of 0); running and tail
#                                             frames and the single-bound
#                                             shorthand; first_value,
#                                             last_value and nth_value of a
#                                             BIGINT, VARCHAR and DOUBLE; a
#                                             descending order; offsets of
#                                             9223372036854775807, past the
#                                             partition, and 0.
#   test_range_frames_with_offsets_equal_duckdb
#                                             a BIGINT key with ties and NULLs
#                                             (both directions, frames before,
#                                             after and around the row, 0
#                                             offsets), an INTEGER key with an
#                                             offset past 32 bits, a DOUBLE key
#                                             with NaN, both infinities, -0.0
#                                             and NULL.
#   test_frame_shapes_equal_duckdb            no PARTITION BY, ranking and LAG
#                                             with a frame they ignore, a WHERE
#                                             and a WHERE no row passes.
#   test_offsets_at_the_ends_of_the_key_types_equal_duckdb
#                                             BIGINT keys at both ends with an
#                                             offset of 9223372036854775807
#                                             that stays in range, INTEGER keys
#                                             at both ends with offsets past 32
#                                             bits.
#   test_every_case_is_run                    each case of cases.sql belongs to
#                                             one of the tests above.
#   test_no_one_sided_range_frame_meets_a_tied_bound
#                                             in every case, each bound value
#                                             of an `UNBOUNDED PRECEDING AND n
#                                             PRECEDING` or `n FOLLOWING AND
#                                             UNBOUNDED FOLLOWING` RANGE frame
#                                             is the key of at most one row of
#                                             its partition.
#   test_a_tied_bound_of_a_one_sided_range_frame_is_found
#                                             the check of the test above
#                                             finds a tied bound value: both
#                                             shapes, both directions, with
#                                             and without PARTITION BY, a
#                                             BIGINT key and an infinity of a
#                                             DOUBLE key; and finds none where
#                                             no key ties or the frame is
#                                             another shape.
#   test_a_range_bound_that_leaves_the_keys_type_fails_as_duckdb_does
#                                             BIGINT subtraction and addition
#                                             and INTEGER subtraction fail at
#                                             step execute (libkomira's
#                                             message, led by "execute: ")
#                                             with DuckDB's overflow error,
#                                             whole.
#   test_frames_duckdb_refuses_fail_at_bind   a frame shape DuckDB's parser
#                                             refuses, a RANGE offset over two
#                                             ORDER BY keys and over a VARCHAR
#                                             key fail at step bind with
#                                             DuckDB's reason.
# =============================================================================

from std.collections import Dict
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
from komira_so_door import REFUSED_AT_EXECUTE
from komira_sql_door import SqlDoor, STEP_RUN, only_batch
from runtime_paths import data_path, read_data

comptime _BIND = "bind"
comptime _EXECUTE = "execute"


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


def _local(query: String) raises -> String:
    """`query` reading the files the oracle wrote."""
    return query.replace(
        "'frames.parquet'", "'" + data_path("frames.parquet") + "'"
    ).replace("'edge.parquet'", "'" + data_path("edge.parquet") + "'")


def _column_type(name: String) -> ArrowType:
    """The type a column of a case has: the table's for a column that passes
    through, the alias prefix's for a window column (n_ BIGINT, d_ DOUBLE,
    s_ VARCHAR), NULL for a name this test does not know."""
    if name == "id":
        return ArrowType.INT64
    if name == "p":
        return ArrowType.INT32
    if name.startswith("n_"):
        return ArrowType.INT64
    if name.startswith("d_"):
        return ArrowType.FLOAT64
    if name.startswith("s_"):
        return ArrowType.STRING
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


def _check(name: String, workers: Int, mut problems: List[String]) raises:
    var label = name + " on " + String(workers) + " workers"
    var query = String("")
    var cases = _cases()
    for i in range(len(cases)):
        if cases[i].name == name:
            query = cases[i].query
    if query == "":
        problems.append(label + ": cases.sql holds no case " + name)
        return
    var door = SqlDoor.open(workers=workers)
    var out = door.ask(_local(query))
    if out.refused():
        problems.append(label + ": refused at " + out.step + ": " + out.reason)
        return
    var table = out.table.take()
    if table.num_chunks() != 1:
        problems.append(label + ": " + String(table.num_chunks()) + " batches")
        return
    var batch = only_batch(table^)
    var typed = _type_problem(batch)
    if typed != "":
        problems.append(label + ": " + typed)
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


def _check_all(var names: List[String]) raises:
    var problems = List[String]()
    for i in range(len(names)):
        _check(names[i], 1, problems)
        _check(names[i], 3, problems)
    var text = String("")
    for i in range(len(problems)):
        text += "\n  " + problems[i]
    assert_equal(len(problems), 0, text)


def _rows() -> List[String]:
    var out = List[String]()
    out.append("rows_sliding")
    out.append("rows_empty_edges")
    out.append("rows_running_and_tail")
    out.append("rows_value_fns")
    out.append("rows_desc")
    out.append("rows_wide_offsets")
    return out^


def _range() -> List[String]:
    var out = List[String]()
    out.append("range_bigint")
    out.append("range_bigint_one_sided")
    out.append("range_bigint_desc")
    out.append("range_int32")
    out.append("range_double")
    return out^


def _shapes() -> List[String]:
    var out = List[String]()
    out.append("no_partition")
    out.append("frame_ignored")
    out.append("over_where")
    out.append("no_row")
    return out^


def _edges() -> List[String]:
    var out = List[String]()
    out.append("edge_bigint_wide")
    out.append("edge_int32_wide")
    return out^


def test_rows_frames_equal_duckdb() raises:
    _check_all(_rows())


def test_range_frames_with_offsets_equal_duckdb() raises:
    _check_all(_range())


def test_frame_shapes_equal_duckdb() raises:
    _check_all(_shapes())


def test_offsets_at_the_ends_of_the_key_types_equal_duckdb() raises:
    _check_all(_edges())


def test_every_case_is_run() raises:
    var known = _rows()
    known.extend(_range())
    known.extend(_shapes())
    known.extend(_edges())
    var cases = _cases()
    assert_equal(len(cases), len(known), "cases in cases.sql")
    for i in range(len(cases)):
        var found = False
        for j in range(len(known)):
            if cases[i].name == known[j]:
                found = True
        assert_true(found, cases[i].name + " belongs to no test")


struct _OneSided(Copyable, Movable):
    """A RANGE frame `UNBOUNDED PRECEDING AND n PRECEDING` or `n FOLLOWING
    AND UNBOUNDED FOLLOWING` of a window: its PARTITION BY column ("" for
    none), its ORDER BY key, and the SQL of the value its offset bound
    measures (`<key> - (<n>)` or `<key> + (<n>)`)."""

    var partition: String
    var key: String
    var bound: String

    def __init__(
        out self, var partition: String, var key: String, var bound: String
    ):
        self.partition = partition^
        self.key = key^
        self.bound = bound^


def _one_sided_frames(query: String) raises -> List[_OneSided]:
    """Each window of `query` whose frame is one of the two RANGE shapes
    DuckDB searches from an index it never computed. A window's text is
    `OVER ([PARTITION BY <p> ]ORDER BY <key>[ DESC] RANGE BETWEEN ...)`."""
    var out = List[_OneSided]()
    var rest = query
    var at = rest.find("OVER (").or_else(-1)
    while at >= 0:
        var close = rest.find(")", at).or_else(-1)
        var spec = String(rest[byte = at + 6 : close])
        var after = String(rest[byte = close + 1 : rest.byte_length()])
        rest = after^
        at = rest.find("OVER (").or_else(-1)
        var r = spec.find(" RANGE BETWEEN ").or_else(-1)
        if r < 0:
            continue
        var frame = String(spec[byte = r + 15 : spec.byte_length()])
        var head = String(spec[byte=0:r])
        var n: String
        var preceding_end: Bool
        var lead = String("UNBOUNDED PRECEDING AND ")
        var tail = String(" FOLLOWING AND UNBOUNDED FOLLOWING")
        if frame.startswith(lead) and frame.endswith(" PRECEDING"):
            n = String(
                frame[byte = lead.byte_length() : frame.byte_length() - 10]
            )
            preceding_end = True
        elif frame.endswith(tail):
            n = String(
                frame[byte = 0 : frame.byte_length() - tail.byte_length()]
            )
            preceding_end = False
        else:
            continue
        var partition = String("")
        var o = head.find("ORDER BY ").or_else(-1)
        assert_true(o >= 0, "a RANGE window orders by a key: " + spec)
        if head.startswith("PARTITION BY "):
            partition = String(head[byte = 13 : o - 1])
        var order = String(head[byte = o + 9 : head.byte_length()])
        var desc = order.endswith(" DESC")
        var key = order
        if desc:
            key = String(order[byte = 0 : order.byte_length() - 5])
        assert_true(
            key.find(" ").or_else(-1) < 0, "a RANGE window's key is a column: " + spec
        )
        # `n PRECEDING` measures toward a smaller key ascending and a larger
        # one descending; `n FOLLOWING` the other way.
        var sign = String(" + ") if preceding_end == desc else String(" - ")
        out.append(_OneSided(partition^, key, key + sign + "(" + n + ")"))
    return out^


def _table_of(query: String) raises -> String:
    """The `read_parquet('<file>')` that `query` reads."""
    var at = query.find("read_parquet('").or_else(-1)
    assert_true(at >= 0, "a case reads a table: " + query)
    var end = query.find("')", at).or_else(-1)
    return String(query[byte = at : end + 2])


def _ties_at_bounds(query: String) raises -> List[String]:
    """Each value a frame of `_one_sided_frames(query)` measures that is the
    key of two or more rows of a partition, as `<bound>: partition <p>, <b>
    held by <c> rows`; empty when there is none. Every row of the table is
    read: a WHERE only drops rows, so a tie among the rows it keeps is a tie
    here too. The bound values are computed by libkomira (komira's arithmetic:
    an infinity or NaN minus or plus n is itself, as in DuckDB). Adding 0
    makes -0.0 and 0.0, which are peers, one value; without PARTITION BY the
    partition column is the constant 0."""
    var out = List[String]()
    var frames = _one_sided_frames(query)
    for i in range(len(frames)):
        var part = frames[i].partition
        if part == "":
            part = "0"
        var sql = (
            "SELECT " + part + " AS p, " + frames[i].key + " + 0 AS k, ("
            + frames[i].bound + ") + 0 AS b FROM " + _table_of(query)
            + " WHERE " + frames[i].key + " IS NOT NULL"
        )
        var door = SqlDoor.open(workers=1)
        var res = door.ask(_local(sql))
        if res.refused():
            raise Error(
                sql + ": refused at " + res.step + ": " + res.reason
            )
        var rows = List[List[String]]()
        var text = render_batch(res^.only_batch(), CanonPolicy.unordered())
        for r in range(len(text.rows)):
            rows.append(text.rows[r].copy())
        var held = Dict[String, Int]()
        for r in range(len(rows)):
            var key = rows[r][0] + "\t" + rows[r][1]
            if key in held:
                held[key] = held[key] + 1
            else:
                held[key] = 1
        var told = Dict[String, Int]()
        for r in range(len(rows)):
            var at = rows[r][0] + "\t" + rows[r][2]
            if at in held and held[at] > 1 and not at in told:
                told[at] = 1
                out.append(
                    frames[i].bound + ": partition " + rows[r][0] + ", "
                    + rows[r][2] + " held by " + String(held[at]) + " rows"
                )
    return out^


def test_no_one_sided_range_frame_meets_a_tied_bound() raises:
    var cases = _cases()
    var problems = List[String]()
    for i in range(len(cases)):
        var name = cases[i].name
        # These cases hold such frames, so the check reads them.
        if (
            name == "range_bigint_one_sided"
            or name == "range_bigint_desc"
            or name == "range_double"
        ):
            assert_true(
                len(_one_sided_frames(cases[i].query)) > 0,
                name + " holds a one-sided RANGE frame",
            )
        var ties = _ties_at_bounds(cases[i].query)
        for j in range(len(ties)):
            problems.append(name + ": " + ties[j])
    var text = String("")
    for i in range(len(problems)):
        text += "\n  " + problems[i]
    assert_equal(len(problems), 0, text)


def _found(query: String, bound: String, partition: String) raises:
    """`_ties_at_bounds(query)` reports a tie of `bound` in `partition`."""
    var ties = _ties_at_bounds(query)
    var head = bound + ": partition " + partition + ", "
    var hit = False
    for i in range(len(ties)):
        if ties[i].startswith(head):
            hit = True
    assert_true(hit, query + " has a tie at " + head)


def test_a_tied_bound_of_a_one_sided_range_frame_is_found() raises:
    var frames = String(" FROM read_parquet('frames.parquet')")
    var w = String("SELECT id, count(*) OVER (")
    # k = n % 60 and p = n % 4, so the keys of partition p are the k with
    # k % 4 = p, each held by many rows, and k - 4 and k + 4 are keys there.
    _found(
        w + "PARTITION BY p ORDER BY k RANGE BETWEEN UNBOUNDED PRECEDING AND"
        " 4 PRECEDING) AS n_c" + frames,
        "k - (4)",
        "0",
    )
    _found(
        w + "PARTITION BY p ORDER BY k DESC RANGE BETWEEN UNBOUNDED PRECEDING"
        " AND 4 PRECEDING) AS n_c" + frames,
        "k + (4)",
        "1",
    )
    _found(
        w + "PARTITION BY p ORDER BY k RANGE BETWEEN 4 FOLLOWING AND"
        " UNBOUNDED FOLLOWING) AS n_c" + frames,
        "k + (4)",
        "2",
    )
    _found(
        w + "PARTITION BY p ORDER BY k DESC RANGE BETWEEN 4 FOLLOWING AND"
        " UNBOUNDED FOLLOWING) AS n_c" + frames,
        "k - (4)",
        "3",
    )
    # Without PARTITION BY every row is one partition, which the check reads
    # with the constant 0 as its partition column.
    _found(
        w + "ORDER BY k RANGE BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING) AS"
        " n_c" + frames,
        "k - (1)",
        "0",
    )
    # -inf - 1 is -inf, the key of 31 rows of partition 3.
    _found(
        w + "PARTITION BY p ORDER BY f RANGE BETWEEN UNBOUNDED PRECEDING AND"
        " 1 PRECEDING) AS n_c" + frames,
        "f - (1)",
        "3",
    )
    # No x of edge.parquet ties, and a frame of another shape is not read.
    var none = _ties_at_bounds(
        w + "ORDER BY x RANGE BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING) AS"
        " n_c FROM read_parquet('edge.parquet')"
    )
    assert_equal(len(none), 0, "edge.parquet has no tied x")
    var other = (
        w + "PARTITION BY p ORDER BY k RANGE BETWEEN 1 PRECEDING AND"
        " 1 FOLLOWING) AS n_c" + frames
    )
    assert_equal(len(_one_sided_frames(other)), 0, other)
    assert_equal(len(_ties_at_bounds(other)), 0, other)


def _fails(query: String, step: String, reason: String) raises:
    for workers in range(1, 4, 2):
        var door = SqlDoor.open(workers=workers)
        var text = _local(query)
        var out = door.ask(text)
        var label = query + " on " + String(workers) + " workers"
        assert_true(out.refused(), label + " fails")
        var got_step = out.step.copy()
        var want_reason = reason
        var got_reason = out.reason.copy()
        if out.step == STEP_RUN:
            # libkomira's refusal: its step is the one named, and its message
            # leads with the step's name.
            var r = door.refusal(door.bind(text))
            got_step = String(_EXECUTE) if r.step == REFUSED_AT_EXECUTE else String(
                "libkomira step " + String(r.step)
            )
            want_reason = step + ": " + reason
            got_reason = r.message.copy()
        assert_equal(got_step, step, label + ": step")
        assert_equal(got_reason, want_reason, label + ": reason")


def test_a_range_bound_that_leaves_the_keys_type_fails_as_duckdb_does() raises:
    var head = String("partition_frame_index: Out of Range Error: Overflow in ")
    var tail = ")! (the RANGE frame bound of the ORDER BY key '"
    var edge = String(" FROM read_parquet('edge.parquet')")
    _fails(
        "SELECT id, sum(x) OVER (ORDER BY k RANGE BETWEEN 1 PRECEDING AND"
        " CURRENT ROW) AS n_sum" + edge,
        String(_EXECUTE),
        head + "subtraction of INT64 (-9223372036854775808 - 1" + tail + "k')",
    )
    _fails(
        "SELECT id, count(*) OVER (ORDER BY k RANGE BETWEEN CURRENT ROW AND"
        " 1 FOLLOWING) AS n_cnt" + edge,
        String(_EXECUTE),
        head + "addition of INT64 (9223372036854775807 + 1" + tail + "k')",
    )
    _fails(
        "SELECT id, count(*) OVER (ORDER BY i RANGE BETWEEN 1 PRECEDING AND"
        " CURRENT ROW) AS n_cnt" + edge,
        String(_EXECUTE),
        head + "subtraction of INT32 (-2147483648 - 1" + tail + "i')",
    )


def test_frames_duckdb_refuses_fail_at_bind() raises:
    var frames = String(" FROM read_parquet('frames.parquet')")
    _fails(
        "SELECT id, sum(v) OVER (ORDER BY id ROWS BETWEEN 1 FOLLOWING AND"
        " CURRENT ROW) AS n_sum" + frames,
        String(_BIND),
        "SQL syntax error: frame starting from following row cannot have"
        " preceding rows",
    )
    _fails(
        "SELECT id, sum(v) OVER (ORDER BY k, id RANGE BETWEEN 1 PRECEDING AND"
        " CURRENT ROW) AS n_sum" + frames,
        String(_BIND),
        "SQL bind error: RANGE frames must have only one ORDER BY expression",
    )
    _fails(
        "SELECT id, sum(v) OVER (ORDER BY t RANGE BETWEEN 1 PRECEDING AND"
        " CURRENT ROW) AS n_sum" + frames,
        String(_BIND),
        "SQL bind error: a RANGE frame with an offset subtracts the offset"
        " from the ORDER BY key, and 't' is VARCHAR, which has no `-` (DuckDB:"
        " no function matches '-(VARCHAR, INTEGER_LITERAL)')",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
