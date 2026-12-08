# =============================================================================
# test_window_value_fns -- LAG, LEAD, FIRST_VALUE, LAST_VALUE, NTH_VALUE
# =============================================================================
#
# Through `_execute_partition_by_sink`. Expected rows are derived by hand from
# docs/design/query_semantics.md §9.4 (no source row: the default, else
# NULL; a NULL default is no default), §9.10 (the value functions respect
# NULLs and read their frame; NULL over an empty frame or past the n-th row)
# and §9.1 (an ordered window's default frame is RANGE UNBOUNDED PRECEDING ..
# CURRENT ROW, so LAST_VALUE is the current row's last peer).
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.record_batch import RecordBatch, RecordBatchBuilder
from arrow.schema import Field, SchemaBuilder
from arrow.string_array import StringArray
from byte_buffer.heap_region import HeapRegion
from physical_plan.physical_plan import PartitionBySinkData
from plan_expr.partition_expr import (
    FRAME_BOUND_CURRENT_ROW,
    FRAME_BOUND_PRECEDING,
    FRAME_BOUND_UNBOUNDED_FOLLOWING,
    FRAME_BOUND_UNBOUNDED_PRECEDING,
    FRAME_UNITS_ROWS,
    PartitionExpr,
    PartitionFrame,
    partition_expr_output_field,
)
from plan_expr.scalar_value import ScalarValue

from op_window.partition_scan_sink import _execute_partition_by_sink


def _i64(vals: List[Int64], valid: List[Bool]) -> Column[HeapRegion]:
    var arr = PrimitiveArray[DType.int64].allocate_nullable(len(vals))
    for i in range(len(vals)):
        arr.store[1](i, vals[i])
        if not valid[i]:
            arr._set_null(i)
    return Column.from_primitive[DType.int64](arr)


def _plain_i64(vals: List[Int64]) -> Column[HeapRegion]:
    var l = List[Scalar[DType.int64]]()
    for v in vals:
        l.append(v)
    return Column.from_primitive[DType.int64](PrimitiveArray[DType.int64].from_list(l))


def _batch(names: List[String], var cols: List[Column[HeapRegion]]) raises -> RecordBatch:
    var sb = SchemaBuilder()
    var bb = RecordBatchBuilder()
    for i in range(len(names)):
        if cols[i].arrow_type.is_timestamp():
            sb.add_field(Field.timestamp(names[i], cols[i].arrow_type, "", True))
        else:
            sb.add_field(Field(names[i], cols[i].arrow_type, True))
    for i in range(len(cols)):
        bb.add_column(cols[i].share())
    return bb.build(sb.build())


def _ts(vals: List[Int64], valid: List[Bool], unit: ArrowType) -> Column[HeapRegion]:
    """A timestamp column of `unit`; a NULL slot holds the value given for it."""
    var arr = PrimitiveArray[DType.int64].allocate_nullable(len(vals))
    for i in range(len(vals)):
        arr.store[1](i, vals[i])
        if not valid[i]:
            arr._set_null(i)
    return Column.from_primitive_with_arrow_type[DType.int64](arr, unit)


def _run(
    var batch: RecordBatch,
    pkeys: List[String],
    okeys: List[String],
    var exprs: List[PartitionExpr],
    nulls_first: List[Bool] = List[Bool](),
) raises -> RecordBatch:
    var sb = SchemaBuilder()
    for i in range(batch.schema.num_columns()):
        sb.add_field(batch.schema.field_at(i))
    for i in range(len(exprs)):
        sb.add_field(partition_expr_output_field(exprs[i], batch.schema, i))
    var desc = List[Bool]()
    for _ in range(len(okeys)):
        desc.append(False)
    var spec = PartitionBySinkData(
        pkeys.copy(), okeys.copy(), desc^, exprs^, sb.build(), nulls_first.copy()
    )
    return _execute_partition_by_sink(batch^, spec)


def _get(rb: RecordBatch, col: Int, row: Int) -> Int64:
    ref c = rb.column_at(col)
    return c._data.get_typed[Scalar[DType.int64]](c._offset + row)


def _null(rb: RecordBatch, col: Int, row: Int) -> Bool:
    return rb.column_at(col).is_null_at(row)


# The fixture: two partitions, g = 1 (o 1..4) and g = 2 (o 1..2), sorted by
# (g, o) already; v holds a NULL at (g=1, o=3) whose slot holds 77.
def _gov() raises -> RecordBatch:
    var g: List[Int64] = [1, 1, 1, 1, 2, 2]
    var o: List[Int64] = [1, 2, 3, 4, 1, 2]
    var v: List[Int64] = [10, 20, 77, 40, 50, 60]
    var vvalid: List[Bool] = [True, True, False, True, True, True]
    var cols = List[Column[HeapRegion]]()
    cols.append(_plain_i64(g))
    cols.append(_plain_i64(o))
    cols.append(_i64(v, vvalid))
    var names: List[String] = ["g", "o", "v"]
    return _batch(names, cols^)


def _check(rb: RecordBatch, col: Int, want: List[Int64], want_null: List[Bool]) raises:
    for r in range(len(want)):
        assert_equal(_null(rb, col, r), want_null[r], "null flag at row " + String(r))
        if not want_null[r]:
            assert_equal(_get(rb, col, r), want[r], "value at row " + String(r))


def test_lag_lead_edge_is_null_without_default() raises:
    # LAG(v): NULL at each partition's first row, and NULL where the source
    # row's v is NULL (g=1, o=4 lags onto the NULL). LEAD(v, 2): NULL in the
    # last two rows of each partition.
    var exprs = List[PartitionExpr]()
    exprs.append(PartitionExpr.lag("v"))
    exprs.append(PartitionExpr.lead("v", 2))
    var pk: List[String] = ["g"]
    var ok: List[String] = ["o"]
    var out = _run(_gov(), pk, ok, exprs^)
    _check(out, 3, [0, 10, 20, 0, 0, 50], [True, False, False, True, True, False])
    _check(out, 4, [0, 40, 0, 0, 0, 0], [True, False, True, True, True, True])


def test_lag_default_answers_the_edge_and_null_default_does_not() raises:
    # LAG(v, 1, 99): 99 at each partition's first row; the NULL source row
    # still answers NULL. LAG(v, 1, NULL) is LAG(v, 1).
    var exprs = List[PartitionExpr]()
    exprs.append(PartitionExpr.lag_default("v", 1, ScalarValue.from_int64(99)))
    exprs.append(PartitionExpr.lag_default("v", 1, ScalarValue.null(DType.int64)))
    var pk: List[String] = ["g"]
    var ok: List[String] = ["o"]
    var out = _run(_gov(), pk, ok, exprs^)
    _check(out, 3, [99, 10, 20, 0, 99, 50], [False, False, False, True, False, False])
    _check(out, 4, [0, 10, 20, 0, 0, 50], [True, False, False, True, True, False])


def test_string_lag_respects_nulls() raises:
    # A STRING value column with a NULL: LAG answers NULL at the edge and on
    # the NULL source, the string elsewhere; LEAD with a default.
    var s = List[String]()
    s.append("a")
    s.append("")
    s.append("c")
    var valid: List[Bool] = [True, False, True]
    var cols = List[Column[HeapRegion]]()
    var o: List[Int64] = [1, 2, 3]
    cols.append(_plain_i64(o))
    cols.append(Column.from_string(StringArray.from_strings_with_validity(s, valid)))
    var names: List[String] = ["o", "s"]
    var exprs = List[PartitionExpr]()
    exprs.append(PartitionExpr.lag("s"))
    exprs.append(PartitionExpr.lead_default("s", 1, ScalarValue.from_string("z")))
    var ok: List[String] = ["o"]
    var out = _run(_batch(names, cols^), List[String](), ok, exprs^)
    var lag_col = out.column_at(2).as_string()
    assert_true(lag_col.is_null(0))
    assert_equal(lag_col.get(1), "a")
    assert_true(lag_col.is_null(2))
    var lead_col = out.column_at(3).as_string()
    assert_true(lead_col.is_null(0))
    assert_equal(lead_col.get(1), "c")
    assert_equal(lead_col.get(2), "z")


def _nullable_order_key_batch() raises -> RecordBatch:
    # o: 3, NULL(slot 5), 1, NULL(slot 9); v: 10, 20, 30, 40.
    var o: List[Int64] = [3, 5, 1, 9]
    var ovalid: List[Bool] = [True, False, True, False]
    var v: List[Int64] = [10, 20, 30, 40]
    var cols = List[Column[HeapRegion]]()
    cols.append(_i64(o, ovalid))
    cols.append(_plain_i64(v))
    var names: List[String] = ["o", "v"]
    return _batch(names, cols^)


def test_lag_lead_follow_the_order_when_the_null_order_keys_come_first() raises:
    # ORDER BY o NULLS FIRST orders the rows (NULL,20) (NULL,40) (1,30) (3,10).
    # LAG(v): NULL, 20, 40, 30. LEAD(v): 40, 30, 10, NULL.
    var exprs = List[PartitionExpr]()
    exprs.append(PartitionExpr.lag("v"))
    exprs.append(PartitionExpr.lead("v"))
    var ok: List[String] = ["o"]
    var nf: List[Bool] = [True]
    var out = _run(
        _nullable_order_key_batch(), List[String](), ok, exprs^, nf
    )
    _check(out, 1, [20, 40, 30, 10], [False, False, False, False])
    _check(out, 2, [0, 20, 40, 30], [True, False, False, False])
    _check(out, 3, [40, 30, 10, 0], [False, False, False, True])


def test_first_and_last_value_frame_the_leading_null_peer_group() raises:
    # Default RANGE frame under NULLS FIRST: the two NULL-key rows are peers
    # at the start. FIRST_VALUE(v) is 20 everywhere; LAST_VALUE(v) is 40 on
    # both NULL rows (the last peer), then 30 and 10.
    var exprs = List[PartitionExpr]()
    exprs.append(PartitionExpr.first_value("v"))
    exprs.append(PartitionExpr.last_value("v"))
    var ok: List[String] = ["o"]
    var nf: List[Bool] = [True]
    var out = _run(
        _nullable_order_key_batch(), List[String](), ok, exprs^, nf
    )
    _check(out, 2, [20, 20, 20, 20], [False, False, False, False])
    _check(out, 3, [40, 40, 30, 10], [False, False, False, False])


def test_first_value_without_a_stated_placement_starts_at_the_smallest_key() raises:
    # The same rows with no placement: NULLs last, so FIRST_VALUE(v) is 30
    # (the row with o = 1) on every row.
    var exprs = List[PartitionExpr]()
    exprs.append(PartitionExpr.first_value("v"))
    var ok: List[String] = ["o"]
    var out = _run(_nullable_order_key_batch(), List[String](), ok, exprs^)
    _check(out, 2, [30, 30, 30, 30], [False, False, False, False])


def test_last_value_default_frame_is_last_peer() raises:
    # One partition, o = 1, 2, 2, 3 (a tie at 2), v = 10, 20, 30, 40.
    # LAST_VALUE(v) under the default RANGE frame: 10, 30, 30, 40 (both peers
    # at o=2 see the frame up to the second of them). FIRST_VALUE(v): 10.
    var o: List[Int64] = [1, 2, 2, 3]
    var v: List[Int64] = [10, 20, 30, 40]
    var cols = List[Column[HeapRegion]]()
    cols.append(_plain_i64(o))
    cols.append(_plain_i64(v))
    var names: List[String] = ["o", "v"]
    var exprs = List[PartitionExpr]()
    exprs.append(PartitionExpr.last_value("v"))
    exprs.append(PartitionExpr.first_value("v"))
    var ok: List[String] = ["o"]
    var out = _run(_batch(names, cols^), List[String](), ok, exprs^)
    _check(out, 2, [10, 30, 30, 40], [False, False, False, False])
    _check(out, 3, [10, 10, 10, 10], [False, False, False, False])


def test_nth_value_counts_frame_rows_and_nulls() raises:
    # NTH_VALUE(v, 2) under the default frame: NULL on a partition's first
    # row (the frame holds one row), then the second row's v. The second row
    # of g=1 is 20; NTH_VALUE(v, 3) reaches the NULL row (o=3) and answers
    # NULL there and after.
    var exprs = List[PartitionExpr]()
    exprs.append(PartitionExpr.nth_value("v", 2))
    exprs.append(PartitionExpr.nth_value("v", 3))
    var pk: List[String] = ["g"]
    var ok: List[String] = ["o"]
    var out = _run(_gov(), pk, ok, exprs^)
    _check(out, 3, [0, 20, 20, 20, 0, 60], [True, False, False, False, True, False])
    _check(out, 4, [0, 0, 0, 0, 0, 0], [True, True, True, True, True, True])


def test_first_value_rows_frame_and_empty_frame() raises:
    # FIRST_VALUE(v) over ROWS BETWEEN 1 PRECEDING AND CURRENT ROW: the row
    # before (or the row itself on a partition's first row); the NULL is
    # respected. LAST_VALUE(v) over ROWS BETWEEN 2 PRECEDING AND 1 PRECEDING:
    # NULL on the first row of a partition (an empty frame).
    var exprs = List[PartitionExpr]()
    exprs.append(
        PartitionExpr.first_value("v").with_frame(
            PartitionFrame(
                FRAME_UNITS_ROWS, FRAME_BOUND_PRECEDING, 1, FRAME_BOUND_CURRENT_ROW, 0
            )
        )
    )
    exprs.append(
        PartitionExpr.last_value("v").with_frame(
            PartitionFrame(
                FRAME_UNITS_ROWS, FRAME_BOUND_PRECEDING, 2, FRAME_BOUND_PRECEDING, 1
            )
        )
    )
    var pk: List[String] = ["g"]
    var ok: List[String] = ["o"]
    var out = _run(_gov(), pk, ok, exprs^)
    _check(out, 3, [10, 10, 20, 0, 50, 50], [False, False, False, True, False, False])
    _check(out, 4, [0, 10, 20, 0, 0, 50], [True, False, False, True, True, False])


def test_last_value_whole_partition() raises:
    # LAST_VALUE(v) over the whole partition: 40 for g=1, 60 for g=2.
    var exprs = List[PartitionExpr]()
    exprs.append(
        PartitionExpr.last_value("v").with_frame(
            PartitionFrame(
                FRAME_UNITS_ROWS,
                FRAME_BOUND_UNBOUNDED_PRECEDING, 0,
                FRAME_BOUND_UNBOUNDED_FOLLOWING, 0,
            )
        )
    )
    var pk: List[String] = ["g"]
    var ok: List[String] = ["o"]
    var out = _run(_gov(), pk, ok, exprs^)
    _check(out, 3, [40, 40, 40, 40, 60, 60], [False, False, False, False, False, False])


# A fixture with a timestamp column: g = 1 (o 1..3) and g = 2 (o 1..2); t holds
# a NULL at (g=1, o=2) whose slot holds 77.
def _got(unit: ArrowType) raises -> RecordBatch:
    var g: List[Int64] = [1, 1, 1, 2, 2]
    var o: List[Int64] = [1, 2, 3, 1, 2]
    var t: List[Int64] = [100, 77, 300, 400, 500]
    var tvalid: List[Bool] = [True, False, True, True, True]
    var cols = List[Column[HeapRegion]]()
    cols.append(_plain_i64(g))
    cols.append(_plain_i64(o))
    cols.append(_ts(t, tvalid, unit))
    var names: List[String] = ["g", "o", "t"]
    return _batch(names, cols^)


def _lag_and_lead_of_a_timestamp_keep_its_unit(unit: ArrowType) raises:
    var exprs = List[PartitionExpr]()
    exprs.append(PartitionExpr.lag("t"))
    exprs.append(PartitionExpr.lead("t"))
    var pk: List[String] = ["g"]
    var ok: List[String] = ["o"]
    var out = _run(_got(unit), pk, ok, exprs^)
    assert_true(out.column_at(3).arrow_type == unit)
    assert_true(out.column_at(4).arrow_type == unit)
    assert_true(out.schema.field_at(3).arrow_type == unit)
    assert_true(out.schema.field_at(4).arrow_type == unit)
    # LAG: NULL at each partition's first row, and NULL where the source row
    # (g=1, o=2) is NULL (so g=1, o=3 lags onto it).
    _check(out, 3, [0, 100, 0, 0, 400], [True, False, True, True, False])
    # LEAD: NULL at each partition's last row, and NULL where the source row
    # is NULL (g=1, o=1 leads onto it); the partition boundary does not leak.
    _check(out, 4, [0, 300, 0, 500, 0], [True, False, True, False, True])


def test_lag_and_lead_of_a_timestamp_us_column_keep_the_type() raises:
    _lag_and_lead_of_a_timestamp_keep_its_unit(ArrowType.TIMESTAMP_US)


def test_lag_and_lead_of_a_timestamp_ms_column_keep_the_type() raises:
    _lag_and_lead_of_a_timestamp_keep_its_unit(ArrowType.TIMESTAMP_MS)


def test_lag_and_lead_of_a_timestamp_s_column_keep_the_type() raises:
    _lag_and_lead_of_a_timestamp_keep_its_unit(ArrowType.TIMESTAMP_S)


def test_lag_and_lead_of_a_timestamp_ns_column_keep_the_type() raises:
    _lag_and_lead_of_a_timestamp_keep_its_unit(ArrowType.TIMESTAMP_NS)


def test_lag_and_lead_of_a_default_unit_timestamp_column_keep_the_type() raises:
    _lag_and_lead_of_a_timestamp_keep_its_unit(ArrowType.TIMESTAMP)


def test_lag_by_two_and_lead_by_two_of_a_timestamp_stop_at_the_partition_edge() raises:
    # LAG(t, 2): NULL on the first two rows of each partition. LEAD(t, 2):
    # NULL on the last two rows of each partition (g=2 has only two rows).
    var exprs = List[PartitionExpr]()
    exprs.append(PartitionExpr.lag("t", 2))
    exprs.append(PartitionExpr.lead("t", 2))
    var pk: List[String] = ["g"]
    var ok: List[String] = ["o"]
    var out = _run(_got(ArrowType.TIMESTAMP_US), pk, ok, exprs^)
    _check(out, 3, [0, 0, 100, 0, 0], [True, True, False, True, True])
    _check(out, 4, [300, 0, 0, 0, 0], [False, True, True, True, True])


def test_first_last_and_nth_value_of_a_timestamp_keep_the_type() raises:
    # Default frame (RANGE UNBOUNDED PRECEDING .. CURRENT ROW), one row per
    # peer group: FIRST_VALUE(t) is each partition's first t, LAST_VALUE(t)
    # the current row's t (NULL on the NULL row), NTH_VALUE(t, 2) is NULL
    # while the frame holds one row and where the second row is NULL, and
    # NTH_VALUE(t, 3) is the third row's t once the frame holds three.
    var exprs = List[PartitionExpr]()
    exprs.append(PartitionExpr.first_value("t"))
    exprs.append(PartitionExpr.last_value("t"))
    exprs.append(PartitionExpr.nth_value("t", 2))
    exprs.append(PartitionExpr.nth_value("t", 3))
    var pk: List[String] = ["g"]
    var ok: List[String] = ["o"]
    var out = _run(_got(ArrowType.TIMESTAMP_MS), pk, ok, exprs^)
    for c in range(3, 7):
        assert_true(out.column_at(c).arrow_type == ArrowType.TIMESTAMP_MS)
        assert_true(out.schema.field_at(c).arrow_type == ArrowType.TIMESTAMP_MS)
    _check(out, 3, [100, 100, 100, 400, 400], [False, False, False, False, False])
    _check(out, 4, [100, 0, 300, 400, 500], [False, True, False, False, False])
    _check(out, 5, [0, 0, 0, 0, 500], [True, True, True, True, False])
    _check(out, 6, [0, 0, 300, 0, 0], [True, True, False, True, True])


def test_a_timestamp_default_is_refused_by_the_sink() raises:
    var exprs = List[PartitionExpr]()
    exprs.append(PartitionExpr.lag_default("t", 1, ScalarValue.from_int64(0)))
    var pk: List[String] = ["g"]
    var ok: List[String] = ["o"]
    var raised = False
    try:
        _ = _run(_got(ArrowType.TIMESTAMP_US), pk, ok, exprs^)
    except:
        raised = True
    assert_true(raised)


def test_a_timestamp_order_key_sorts_the_partitions_in_time_order() raises:
    # ORDER BY t over rows given out of order, within two partitions. The
    # output is in (g, t) order and LAG(v) follows that order, not the input's.
    var g: List[Int64] = [2, 1, 2, 1, 1]
    var t: List[Int64] = [20, 40, 10, 30, 50]
    var v: List[Int64] = [1, 2, 3, 4, 5]
    var tvalid: List[Bool] = [True, True, True, True, True]
    var cols = List[Column[HeapRegion]]()
    cols.append(_plain_i64(g))
    cols.append(_ts(t, tvalid, ArrowType.TIMESTAMP_US))
    cols.append(_plain_i64(v))
    var names: List[String] = ["g", "t", "v"]
    var exprs = List[PartitionExpr]()
    exprs.append(PartitionExpr.lag("v"))
    exprs.append(PartitionExpr.row_number())
    var pk: List[String] = ["g"]
    var ok: List[String] = ["t"]
    var out = _run(_batch(names, cols^), pk, ok, exprs^)
    # Sorted: (1,30,v4) (1,40,v2) (1,50,v5) (2,10,v3) (2,20,v1).
    assert_true(out.column_at(1).arrow_type == ArrowType.TIMESTAMP_US)
    _check(out, 0, [1, 1, 1, 2, 2], [False, False, False, False, False])
    _check(out, 1, [30, 40, 50, 10, 20], [False, False, False, False, False])
    _check(out, 2, [4, 2, 5, 3, 1], [False, False, False, False, False])
    _check(out, 3, [0, 4, 2, 0, 3], [True, False, False, True, False])
    _check(out, 4, [1, 2, 3, 1, 2], [False, False, False, False, False])


def test_a_timestamp_ms_order_key_puts_null_last_and_keeps_peers_together() raises:
    # ORDER BY t over TIMESTAMP_MS with a tie at 20 and a NULL (slot 5, which
    # collides with a real key): the NULL sorts last and the tied rows are
    # peers, so RANK gives them the same rank. FIRST_VALUE(v) is the row with
    # the smallest t, on every row.
    var t: List[Int64] = [20, 5, 10, 20]
    var tvalid: List[Bool] = [True, False, True, True]
    var v: List[Int64] = [1, 2, 3, 4]
    var cols = List[Column[HeapRegion]]()
    cols.append(_ts(t, tvalid, ArrowType.TIMESTAMP_MS))
    cols.append(_plain_i64(v))
    var names: List[String] = ["t", "v"]
    var exprs = List[PartitionExpr]()
    exprs.append(PartitionExpr.rank())
    exprs.append(PartitionExpr.first_value("v"))
    var ok: List[String] = ["t"]
    var out = _run(_batch(names, cols^), List[String](), ok, exprs^)
    assert_true(out.column_at(0).arrow_type == ArrowType.TIMESTAMP_MS)
    _check(out, 0, [10, 20, 20, 0], [False, False, False, True])
    _check(out, 2, [1, 2, 2, 4], [False, False, False, False])
    _check(out, 3, [3, 3, 3, 3], [False, False, False, False])


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
