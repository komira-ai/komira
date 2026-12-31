# =============================================================================
# libkomira runs plans: operators over small Parquet tables, run from a bound plan
# =============================================================================
#
# Covers: plans bound from SQL in this process and run by the published
# libkomira (`komira_plan_stream`), over small Parquet tables the test writes: a
# CTE read twice; correlated and uncorrelated subqueries (EXISTS, NOT EXISTS, a
# scalar comparison, IN and a NULL-aware NOT IN); inner, LEFT, FULL, SEMI and
# ANTI joins over NULL keys; UNION, INTERSECT and EXCEPT over a NULL; a ROWS
# frame and a RANGE frame window and the ranking functions;
# a row_number() <= K filter per partition; ORDER BY with LIMIT and OFFSET and
# explicit NULL placement; DISTINCT and COUNT(DISTINCT); GROUP BY a DATE32, a
# BOOL, a DECIMAL and a DATE32 plus BOOL pair; a SUM of INT64 widened to 128
# bits; a FLOAT64 SUM equal on 1, 3 and 7 workers.
#
# Every expected row is computed in the test from the values it wrote. NULL is
# the integer NULL_CELL in a row; rows are compared as a multiset unless the
# test is about the order. How the engine cuts the CTE and what its optimizer
# says of a scalar subquery are sdk_exec's test_run_plan.
#
# What each test proves:
#   * test_a_cte_read_twice_answers_both_readers: a grouped CTE read by both
#     branches of a UNION ALL answers each group twice.
#   * test_correlated_exists_and_not_exists_split_the_rows: EXISTS and NOT
#     EXISTS on a correlated key keep the matching and the unmatched rows, a
#     NULL key matching nothing.
#   * test_a_correlated_scalar_subquery_compares_per_row: v above the average
#     v of its own key keeps the rows above their group's average.
#   * test_a_scalar_subquery_in_a_filter_runs: v equal to the maximum v of the
#     table keeps the row holding it.
#   * test_in_and_not_in_follow_null_semantics: IN keeps the keys the body
#     holds and NOT IN against a body holding NULL keeps no row.
#   * test_joins_keep_the_unmatched_side_by_kind: inner, LEFT and FULL joins
#     over a NULL key give the DuckDB rows, the NULL keys never matching.
#   * test_semi_and_anti_joins_never_match_a_null_key: EXISTS keeps the rows
#     with a partner and NOT EXISTS the rest, a NULL key among the rest.
#   * test_a_cross_join_counts_the_product: a cross join of 4 and 3 rows has
#     12 rows.
#   * test_intersect_and_except_treat_null_as_a_value: INTERSECT, EXCEPT and
#     UNION over a NULL key keep the NULL as one value.
#   * test_a_rows_frame_slides_over_the_ordered_partition: a sum over one
#     preceding row to the current row, per partition.
#   * test_a_range_frame_takes_the_peers_of_the_current_row: a running sum
#     over RANGE gives tied rows the same total, and rank and dense_rank
#     differ over the ties.
#   * test_a_row_number_filter_keeps_the_top_rows_of_each_partition: rn <= 2
#     keeps the first two rows of each partition.
#   * test_order_by_limit_and_offset_cut_the_sorted_rows: ORDER BY with LIMIT
#     and OFFSET returns the slice in order, with NULLS FIRST and NULLS LAST.
#   * test_distinct_and_count_distinct_collapse_duplicates: SELECT DISTINCT
#     keeps one row per value (NULL one), and COUNT(DISTINCT) ignores NULL,
#     ungrouped and per group.
#   * test_date_bool_and_decimal_keys_group_with_a_null_group: GROUP BY a
#     DATE32, a BOOL and a DECIMAL(12, 2) gives one group per value, the NULL
#     key one group, and the key keeps its type.
#   * test_a_date_and_bool_pair_groups_by_both: GROUP BY d, b gives one group
#     per pair, a NULL in either column a value of its own.
#   * test_an_int64_sum_is_exact_past_int64: four INT64 maxima in two row
#     groups sum to 4 * (2^63 - 1) as DECIMAL128, {max, max, min, min} to -2,
#     and an all-NULL sum is NULL.
#   * test_a_float_sum_is_the_same_on_every_worker_count: rows 1e16, 1, -1e16,
#     1 in single-row row groups sum to exactly 1.0 on 1, 3 and 7 workers,
#     ungrouped and per group.
#   * test_a_wrong_library_fails_every_check: each test above fails on
#     the wrong-row stand-in, once answering every call and once refusing it.
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.boolean_array import BooleanArray
from arrow.column import Column
from arrow.decimal_array import Decimal128Array
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatch, RecordBatchBuilder, SchemaBuilder
from komira_so_door import (
    LIBKOMIRA,
    Check,
    require_each_fails,
)
from komira_sql_door import SqlDoor, only_batch, open_sql_door
from parquet_writer.record_batch_writer import (
    write_record_batch_to_parquet_bytes,
)
from runtime_paths import test_tmpdir
from scalar_arithmetic.decimal_arith import I128

comptime NULL_CELL = -1000000


def _save(path: String, batch: RecordBatch, rows_per_group: Int) raises:
    var bytes = write_record_batch_to_parquet_bytes(
        batch, max_rows_per_rg=rows_per_group
    )
    var fh = open(path, "w")
    fh.write_bytes(Span(bytes))
    fh^.close()


def _int_table(
    mut door: SqlDoor,
    name: String,
    columns: List[String],
    cells: List[List[Int]],
    rows_per_group: Int = 4,
) raises:
    """Register `name`: INT64 columns `columns` (one list of `cells` per
    column, NULL_CELL for NULL) in a Parquet file of row groups of
    `rows_per_group` rows."""
    var n = len(cells[0])
    var sb = SchemaBuilder()
    var rb = RecordBatchBuilder()
    for c in range(len(columns)):
        var arr = PrimitiveArray[DType.int64].allocate_nullable(n)
        for i in range(n):
            if cells[c][i] == NULL_CELL:
                arr._set_null(i)
            else:
                arr.set(i, Int64(cells[c][i]))
        sb.add_field(Field(columns[c], ArrowType.INT64, True))
        rb.add_column(Column.from_primitive[DType.int64](arr^))
    var path = (
        test_tmpdir() + "/run_plan_operators_" + name + ".parquet"
    )
    _save(path, rb.build(sb.build()), rows_per_group)
    door.register_parquet(name, path)


def _cell(ref batch: RecordBatch, c: Int, i: Int) raises -> Int:
    ref col = batch.column_at(c)
    if col.is_null_at(i):
        return NULL_CELL
    if col.arrow_type == ArrowType.INT64:
        return Int(col.as_primitive[DType.int64]().get(i))
    if col.arrow_type == ArrowType.INT32 or col.arrow_type == ArrowType.DATE32:
        return Int(col.as_primitive[DType.int32]().get(i))
    if col.arrow_type == ArrowType.BOOL:
        if col.as_boolean().get(i):
            return 1
        return 0
    if col.arrow_type == ArrowType.DECIMAL128:
        return Int(col.as_decimal128().get_i128(i))
    raise Error("the cell type is not one of the test's")


def _batch(mut door: SqlDoor, sql: String) raises -> RecordBatch:
    """The one batch of the answer of `sql`, bound here and run by the library."""
    return only_batch(door.run(door.bind(sql)))


def _rows(mut door: SqlDoor, sql: String) raises -> List[List[Int]]:
    """Every row of the answer as its cells; raises on a refusal."""
    var batch = _batch(door, sql)
    var rows = List[List[Int]]()
    for i in range(batch.num_rows()):
        var row = List[Int]()
        for c in range(batch.num_columns()):
            row.append(_cell(batch, c, i))
        rows.append(row^)
    return rows^


def _before(a: List[Int], b: List[Int]) -> Bool:
    for c in range(len(a)):
        if a[c] != b[c]:
            return a[c] < b[c]
    return False


def _sorted(var rows: List[List[Int]]) -> List[List[Int]]:
    for i in range(1, len(rows)):
        var j = i
        while j > 0 and _before(rows[j], rows[j - 1]):
            var tmp = rows[j].copy()
            rows[j] = rows[j - 1].copy()
            rows[j - 1] = tmp^
            j -= 1
    return rows^


def _want(*rows: List[Int]) -> List[List[Int]]:
    var out = List[List[Int]]()
    for r in rows:
        out.append(r.copy())
    return out^


def _row(*cells: Int) -> List[Int]:
    var out = List[Int]()
    for c in cells:
        out.append(c)
    return out^


def _assert_rows(got: List[List[Int]], want: List[List[Int]]) raises:
    assert_equal(len(got), len(want))
    for r in range(len(want)):
        assert_equal(len(got[r]), len(want[r]))
        for c in range(len(want[r])):
            assert_equal(got[r][c], want[r][c], "row " + String(r) + " cell " + String(c))


def _run_as_set(
    mut door: SqlDoor, sql: String, want: List[List[Int]]
) raises:
    var got = _rows(door, sql)
    _assert_rows(_sorted(got^), _sorted(want.copy()))


def _run_in_order(
    mut door: SqlDoor, sql: String, want: List[List[Int]]
) raises:
    _assert_rows(_rows(door, sql), want)


comptime _N = NULL_CELL


def _a_and_b(library: Int) raises -> SqlDoor:
    """a(id, k, v) and b(k, x): the tables the joins, subqueries and set
    operations read."""
    var door = open_sql_door(library)
    _int_table(
        door,
        "a",
        [String("id"), String("k"), String("v")],
        [[1, 2, 3, 4], [1, 2, 2, _N], [10, 20, 30, 40]],
    )
    _int_table(
        door,
        "b",
        [String("k"), String("x")],
        [[2, 3, _N], [20, 30, 40]],
    )
    return door^


def _a_cte_read_twice_answers_both_readers(library: Int) raises:
    var door = open_sql_door(library)
    _int_table(
        door,
        "s",
        [String("region"), String("qty")],
        [[1, 1, 2, 2, 3], [1, 2, 3, 4, 5]],
    )
    var sql = String(
        "with t as (select region, count(*) as n from s group by region)"
        " select region, n from t union all select region, n from t"
    )
    var want = _want(
        _row(1, 2), _row(1, 2), _row(2, 2), _row(2, 2), _row(3, 1), _row(3, 1)
    )
    _run_as_set(door, sql, want)


def _correlated_exists_and_not_exists_split_the_rows(library: Int) raises:
    var door = _a_and_b(library)
    _run_as_set(
        door,
        "select id from a where exists (select 1 from b where b.k = a.k)",
        _want(_row(2), _row(3)),
    )
    _run_as_set(
        door,
        "select id from a where not exists (select 1 from b where b.k = a.k)",
        _want(_row(1), _row(4)),
    )


def _a_correlated_scalar_subquery_compares_per_row(library: Int) raises:
    var door = open_sql_door(library)
    _int_table(
        door,
        "p",
        [String("id"), String("g"), String("v")],
        [[1, 2, 3, 4, 5], [1, 1, 1, 2, 2], [10, 20, 60, 5, 7]],
    )
    _run_as_set(
        door,
        "select id from p where v > (select avg(v) from p q where q.g = p.g)",
        _want(_row(3), _row(5)),
    )


def _a_scalar_subquery_in_a_filter_runs(library: Int) raises:
    var door = _a_and_b(library)
    var sql = String("select id from a where v = (select max(v) from a)")
    _run_as_set(door, sql, _want(_row(4)))


def _in_and_not_in_follow_null_semantics(library: Int) raises:
    var door = _a_and_b(library)
    _run_as_set(
        door,
        "select id from a where k in (select k from b)",
        _want(_row(2), _row(3)),
    )
    _run_as_set(
        door,
        "select id from a where k not in (select k from b)",
        List[List[Int]](),
    )
    _run_as_set(
        door,
        "select id from a where k not in (select k from b where k is not null)",
        _want(_row(1)),
    )


def _joins_keep_the_unmatched_side_by_kind(library: Int) raises:
    var door = _a_and_b(library)
    _run_as_set(
        door,
        "select a.id, b.x from a join b on a.k = b.k",
        _want(_row(2, 20), _row(3, 20)),
    )
    _run_as_set(
        door,
        "select a.id, b.x from a left join b on a.k = b.k",
        _want(_row(1, _N), _row(2, 20), _row(3, 20), _row(4, _N)),
    )
    _run_as_set(
        door,
        "select a.id, b.x from a full join b on a.k = b.k",
        _want(
            _row(1, _N),
            _row(2, 20),
            _row(3, 20),
            _row(4, _N),
            _row(_N, 30),
            _row(_N, 40),
        ),
    )


def _semi_and_anti_joins_never_match_a_null_key(library: Int) raises:
    var door = _a_and_b(library)
    _run_as_set(
        door,
        "select id from a where k in (select k from b where x >= 20)",
        _want(_row(2), _row(3)),
    )
    _run_as_set(
        door,
        "select id from a where not exists"
        " (select 1 from b where b.k = a.k and b.x >= 20)",
        _want(_row(1), _row(4)),
    )


def _a_cross_join_counts_the_product(library: Int) raises:
    var door = _a_and_b(library)
    _run_as_set(
        door, "select count(*) from a cross join b", _want(_row(12))
    )


def _intersect_and_except_treat_null_as_a_value(library: Int) raises:
    var door = _a_and_b(library)
    _run_as_set(
        door,
        "select k from a intersect select k from b",
        _want(_row(2), _row(_N)),
    )
    _run_as_set(
        door,
        "select k from a except select k from b",
        _want(_row(1)),
    )
    _run_as_set(
        door,
        "select k from a union select k from b",
        _want(_row(1), _row(2), _row(3), _row(_N)),
    )


def _windows(library: Int) raises -> SqlDoor:
    """w(p, o, v): partition 1 has orders 1 to 4, partition 2 has 1, 2 and 2."""
    var door = open_sql_door(library)
    _int_table(
        door,
        "w",
        [String("p"), String("o"), String("v")],
        [
            [1, 1, 1, 1, 2, 2, 2],
            [1, 2, 3, 4, 1, 2, 2],
            [10, 20, 30, 40, 5, 6, 7],
        ],
        rows_per_group=3,
    )
    return door^


def _a_rows_frame_slides_over_the_ordered_partition(library: Int) raises:
    var door = _windows(library)
    _run_as_set(
        door,
        "select p, v, sum(v) over (partition by p order by o, v"
        " rows between 1 preceding and current row) from w",
        _want(
            _row(1, 10, 10),
            _row(1, 20, 30),
            _row(1, 30, 50),
            _row(1, 40, 70),
            _row(2, 5, 5),
            _row(2, 6, 11),
            _row(2, 7, 13),
        ),
    )


def _a_range_frame_takes_the_peers_of_the_current_row(library: Int) raises:
    var door = _windows(library)
    _run_as_set(
        door,
        "select p, v, sum(v) over (partition by p order by o"
        " range between unbounded preceding and current row) from w",
        _want(
            _row(1, 10, 10),
            _row(1, 20, 30),
            _row(1, 30, 60),
            _row(1, 40, 100),
            _row(2, 5, 5),
            _row(2, 6, 18),
            _row(2, 7, 18),
        ),
    )
    _run_as_set(
        door,
        "select v, rank() over (partition by p order by o),"
        " dense_rank() over (partition by p order by o)"
        " from w where p = 2",
        _want(_row(5, 1, 1), _row(6, 2, 2), _row(7, 2, 2)),
    )


def _a_row_number_filter_keeps_the_top_rows_of_each_partition(library: Int) raises:
    var door = _windows(library)
    _run_as_set(
        door,
        "select p, o, v from (select p, o, v, row_number() over"
        " (partition by p order by o desc, v) as rn from w) where rn <= 2",
        _want(_row(1, 4, 40), _row(1, 3, 30), _row(2, 2, 6), _row(2, 2, 7)),
    )


def _order_by_limit_and_offset_cut_the_sorted_rows(library: Int) raises:
    var door = open_sql_door(library)
    _int_table(
        door,
        "x",
        [String("x")],
        [[5, _N, 3, 9, 1, 7]],
        rows_per_group=2,
    )
    _run_in_order(
        door,
        "select x from x order by x asc nulls last limit 2 offset 1",
        _want(_row(3), _row(5)),
    )
    _run_in_order(
        door,
        "select x from x order by x desc nulls first limit 2",
        _want(_row(_N), _row(9)),
    )
    _run_in_order(
        door,
        "select x from x order by x asc nulls last limit 3 offset 4",
        _want(_row(9), _row(_N)),
    )


def _distinct_and_count_distinct_collapse_duplicates(library: Int) raises:
    var door = open_sql_door(library)
    _int_table(
        door,
        "d",
        [String("g"), String("k")],
        [[1, 1, 1, 2, 2, 2], [5, 5, _N, 6, _N, _N]],
        rows_per_group=2,
    )
    _run_as_set(
        door, "select distinct k from d", _want(_row(5), _row(6), _row(_N))
    )
    _run_as_set(
        door, "select distinct g, k from d",
        _want(_row(1, 5), _row(1, _N), _row(2, 6), _row(2, _N)),
    )
    _run_as_set(door, "select count(distinct k) from d", _want(_row(2)))
    _run_as_set(
        door,
        "select g, count(distinct k), count(*) from d group by g",
        _want(_row(1, 1, 3), _row(2, 1, 3)),
    )


def _keys_table(mut door: SqlDoor) raises:
    """t(d DATE32, b BOOL, m DECIMAL(12, 2), v INT64), 8 rows."""
    var n = 8
    var days = [-5, -5, 0, 0, 19000, _N, _N, 19000]
    var flags = [1, 0, 1, _N, 0, 1, 0, 1]
    var cents = [150, -250, 150, _N, -250, _N, 150, 99]
    var d = PrimitiveArray[DType.int32].allocate_nullable(n)
    var b = BooleanArray.allocate_nullable(n)
    var m = Decimal128Array.allocate_nullable(n, 12, 2)
    var v = PrimitiveArray[DType.int64].allocate(n)
    for i in range(n):
        if days[i] == _N:
            d._set_null(i)
        else:
            d.set(i, Int32(days[i]))
        if flags[i] == _N:
            b._set_null(i)
        else:
            b.set(i, flags[i] == 1)
        if cents[i] == _N:
            m.set_null(i)
        else:
            m.set_i128(i, Scalar[DType.int64](cents[i]).cast[DType.int128]())
        v.set(i, Int64(i + 1))
    var sb = SchemaBuilder()
    var rb = RecordBatchBuilder()
    sb.add_field(Field("d", ArrowType.DATE32, True))
    rb.add_column(
        Column.from_primitive_with_arrow_type[DType.int32](d^, ArrowType.DATE32)
    )
    sb.add_field(Field("b", ArrowType.BOOL, True))
    rb.add_column(Column.from_boolean(b))
    sb.add_field(Field.decimal128("m", 12, 2, True))
    rb.add_column(Column.from_decimal128(m^))
    sb.add_field(Field("v", ArrowType.INT64, False))
    rb.add_column(Column.from_primitive[DType.int64](v^))
    var path = test_tmpdir() + "/run_plan_operators_keys.parquet"
    _save(path, rb.build(sb.build()), 3)
    door.register_parquet("kt", path)


def _date_bool_and_decimal_keys_group_with_a_null_group(library: Int) raises:
    var door = open_sql_door(library)
    _keys_table(door)
    # rows (d, b, m, v): v is the 1-based row number.
    _run_as_set(
        door,
        "select d, count(*), sum(v) from kt group by d",
        _want(
            _row(-5, 2, 3),
            _row(0, 2, 7),
            _row(19000, 2, 13),
            _row(_N, 2, 13),
        ),
    )
    _run_as_set(
        door,
        "select b, count(*), sum(v) from kt group by b",
        _want(_row(1, 4, 1 + 3 + 6 + 8), _row(0, 3, 2 + 5 + 7), _row(_N, 1, 4)),
    )
    _run_as_set(
        door,
        "select m, count(*), sum(v) from kt group by m",
        _want(
            _row(150, 3, 1 + 3 + 7),
            _row(-250, 2, 2 + 5),
            _row(99, 1, 8),
            _row(_N, 2, 4 + 6),
        ),
    )
    var batch = _batch(door, "select d, b, m from kt group by d, b, m")
    assert_true(batch.column_at(0).arrow_type == ArrowType.DATE32)
    assert_true(batch.column_at(1).arrow_type == ArrowType.BOOL)
    assert_true(batch.column_at(2).arrow_type == ArrowType.DECIMAL128)


def _a_date_and_bool_pair_groups_by_both(library: Int) raises:
    var door = open_sql_door(library)
    _keys_table(door)
    _run_as_set(
        door,
        "select d, b, count(*) from kt group by d, b",
        _want(
            _row(-5, 1, 1),
            _row(-5, 0, 1),
            _row(0, 1, 1),
            _row(0, _N, 1),
            _row(19000, 0, 1),
            _row(19000, 1, 1),
            _row(_N, 1, 1),
            _row(_N, 0, 1),
        ),
    )


def _an_int64_sum_is_exact_past_int64(library: Int) raises:
    var door = open_sql_door(library, workers=3)
    var big = 9223372036854775807
    _int_table(
        door,
        "big",
        [String("i")],
        [[big, big, big, big]],
        rows_per_group=2,
    )
    _int_table(
        door,
        "cancel",
        [String("i")],
        [[big, big, -big - 1, -big - 1]],
        rows_per_group=2,
    )
    _int_table(
        door, "nulls", [String("i")], [[_N, _N]], rows_per_group=1
    )
    var batch = _batch(door, "select sum(i) from big")
    assert_true(batch.column_at(0).arrow_type == ArrowType.DECIMAL128)
    var wide = Scalar[DType.int64](big).cast[DType.int128]()
    var want: I128 = wide * Scalar[DType.int64](4).cast[DType.int128]()
    assert_true(batch.column_at(0).as_decimal128().get_i128(0) == want)
    _run_as_set(door, "select sum(i) from cancel", _want(_row(-2)))
    _run_as_set(door, "select sum(i) from nulls", _want(_row(_N)))


def _float_table(mut door: SqlDoor) raises:
    """f(g, v): groups 1 and 2 each hold 1e16, 1.0, -1e16, 1.0 in file order,
    one row per row group."""
    var vals = [1.0e16, 1.0, -1.0e16, 1.0, 1.0e16, 1.0, -1.0e16, 1.0]
    var g = PrimitiveArray[DType.int64].allocate(8)
    var v = PrimitiveArray[DType.float64].allocate(8)
    for i in range(8):
        g.set(i, Int64(i // 4 + 1))
        v.set(i, vals[i])
    var sb = SchemaBuilder()
    var rb = RecordBatchBuilder()
    sb.add_field(Field("g", ArrowType.INT64, False))
    rb.add_column(Column.from_primitive[DType.int64](g^))
    sb.add_field(Field("v", ArrowType.FLOAT64, False))
    rb.add_column(Column.from_primitive[DType.float64](v^))
    var path = test_tmpdir() + "/run_plan_operators_floats.parquet"
    _save(path, rb.build(sb.build()), 1)
    door.register_parquet("f", path)


def _a_float_sum_is_the_same_on_every_worker_count(library: Int) raises:
    var workers = [1, 3, 7]
    for w in range(len(workers)):
        var door = open_sql_door(library, workers=workers[w])
        _float_table(door)
        var total = _batch(door, "select sum(v) from f")
        assert_equal(total.num_rows(), 1)
        assert_equal(total.column_at(0).as_primitive[DType.float64]().get(0), 1.0)
        var grouped = _batch(door, "select g, sum(v) from f group by g order by g")
        assert_equal(grouped.num_rows(), 2)
        for r in range(2):
            assert_equal(Int(grouped.column_at(0).as_primitive[DType.int64]().get(r)), r + 1)
            assert_equal(
                grouped.column_at(1).as_primitive[DType.float64]().get(r), 1.0
            )


def test_a_cte_read_twice_answers_both_readers() raises:
    _a_cte_read_twice_answers_both_readers(LIBKOMIRA)


def test_correlated_exists_and_not_exists_split_the_rows() raises:
    _correlated_exists_and_not_exists_split_the_rows(LIBKOMIRA)


def test_a_correlated_scalar_subquery_compares_per_row() raises:
    _a_correlated_scalar_subquery_compares_per_row(LIBKOMIRA)


def test_a_scalar_subquery_in_a_filter_runs() raises:
    _a_scalar_subquery_in_a_filter_runs(LIBKOMIRA)


def test_in_and_not_in_follow_null_semantics() raises:
    _in_and_not_in_follow_null_semantics(LIBKOMIRA)


def test_joins_keep_the_unmatched_side_by_kind() raises:
    _joins_keep_the_unmatched_side_by_kind(LIBKOMIRA)


def test_semi_and_anti_joins_never_match_a_null_key() raises:
    _semi_and_anti_joins_never_match_a_null_key(LIBKOMIRA)


def test_a_cross_join_counts_the_product() raises:
    _a_cross_join_counts_the_product(LIBKOMIRA)


def test_intersect_and_except_treat_null_as_a_value() raises:
    _intersect_and_except_treat_null_as_a_value(LIBKOMIRA)


def test_a_rows_frame_slides_over_the_ordered_partition() raises:
    _a_rows_frame_slides_over_the_ordered_partition(LIBKOMIRA)


def test_a_range_frame_takes_the_peers_of_the_current_row() raises:
    _a_range_frame_takes_the_peers_of_the_current_row(LIBKOMIRA)


def test_a_row_number_filter_keeps_the_top_rows_of_each_partition() raises:
    _a_row_number_filter_keeps_the_top_rows_of_each_partition(LIBKOMIRA)


def test_order_by_limit_and_offset_cut_the_sorted_rows() raises:
    _order_by_limit_and_offset_cut_the_sorted_rows(LIBKOMIRA)


def test_distinct_and_count_distinct_collapse_duplicates() raises:
    _distinct_and_count_distinct_collapse_duplicates(LIBKOMIRA)


def test_date_bool_and_decimal_keys_group_with_a_null_group() raises:
    _date_bool_and_decimal_keys_group_with_a_null_group(LIBKOMIRA)


def test_a_date_and_bool_pair_groups_by_both() raises:
    _a_date_and_bool_pair_groups_by_both(LIBKOMIRA)


def test_an_int64_sum_is_exact_past_int64() raises:
    _an_int64_sum_is_exact_past_int64(LIBKOMIRA)


def test_a_float_sum_is_the_same_on_every_worker_count() raises:
    _a_float_sum_is_the_same_on_every_worker_count(LIBKOMIRA)


def test_a_wrong_library_fails_every_check() raises:
    var names = List[String]()
    var checks = List[Check]()
    names.append("a_cte_read_twice_answers_both_readers")
    checks.append(_a_cte_read_twice_answers_both_readers)
    names.append("correlated_exists_and_not_exists_split_the_rows")
    checks.append(_correlated_exists_and_not_exists_split_the_rows)
    names.append("a_correlated_scalar_subquery_compares_per_row")
    checks.append(_a_correlated_scalar_subquery_compares_per_row)
    names.append("a_scalar_subquery_in_a_filter_runs")
    checks.append(_a_scalar_subquery_in_a_filter_runs)
    names.append("in_and_not_in_follow_null_semantics")
    checks.append(_in_and_not_in_follow_null_semantics)
    names.append("joins_keep_the_unmatched_side_by_kind")
    checks.append(_joins_keep_the_unmatched_side_by_kind)
    names.append("semi_and_anti_joins_never_match_a_null_key")
    checks.append(_semi_and_anti_joins_never_match_a_null_key)
    names.append("a_cross_join_counts_the_product")
    checks.append(_a_cross_join_counts_the_product)
    names.append("intersect_and_except_treat_null_as_a_value")
    checks.append(_intersect_and_except_treat_null_as_a_value)
    names.append("a_rows_frame_slides_over_the_ordered_partition")
    checks.append(_a_rows_frame_slides_over_the_ordered_partition)
    names.append("a_range_frame_takes_the_peers_of_the_current_row")
    checks.append(_a_range_frame_takes_the_peers_of_the_current_row)
    names.append("a_row_number_filter_keeps_the_top_rows_of_each_partition")
    checks.append(_a_row_number_filter_keeps_the_top_rows_of_each_partition)
    names.append("order_by_limit_and_offset_cut_the_sorted_rows")
    checks.append(_order_by_limit_and_offset_cut_the_sorted_rows)
    names.append("distinct_and_count_distinct_collapse_duplicates")
    checks.append(_distinct_and_count_distinct_collapse_duplicates)
    names.append("date_bool_and_decimal_keys_group_with_a_null_group")
    checks.append(_date_bool_and_decimal_keys_group_with_a_null_group)
    names.append("a_date_and_bool_pair_groups_by_both")
    checks.append(_a_date_and_bool_pair_groups_by_both)
    names.append("an_int64_sum_is_exact_past_int64")
    checks.append(_an_int64_sum_is_exact_past_int64)
    names.append("a_float_sum_is_the_same_on_every_worker_count")
    checks.append(_a_float_sum_is_the_same_on_every_worker_count)
    require_each_fails(names, checks)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
